-- ============================================================================
-- Přihlášení přes Kamosféru pro hry (první je Hlubina 9).
--
-- Kamosféra je poskytovatel přihlášení (Supabase OAuth 2.1 Server). Hra pošle
-- dítě sem, dítě se přihlásí a na stránce /oauth/souhlas hře výslovně povolí,
-- co smí vidět. Hra pak dostane přístupový token. Ten je ale stejný jako
-- běžné přihlášení v Kamosféře, jen má navíc `client_id` (kterou hru).
--
-- Proto tahle migrace drží, že token hry neotevře NIC kromě jediné funkce
-- hra_profil(): přezdívka, body a potvrzení kamarádi. Nikdy e-mail, jméno,
-- zprávy, příspěvky ani nic dalšího. Ochrana má tři vrstvy:
--
--   1. Před každým dotazem na API (PostgREST) se podívá, jestli jde o token
--      hry. Když ano a nevolá hra_profil(), dotaz skončí chybou 403.
--   2. Na všech tabulkách v `public` (i na úložišti obrázků a odběrech naživo)
--      je omezující pravidlo: token hry nevidí ani nezapíše žádný řádek.
--   3. member_ok() je pro token hry vždy false, takže všechny funkce za
--      bránou (zprávy, pevnosti, hry…) ho odmítnou.
--
-- Přístup jde kdykoli odebrat v Nastavení (Hry s přístupem) — Supabase pak
-- smaže tokeny té hry pro to dítě.
-- Test: supabase/tests/10_prihlaseni_pro_hry.sql
-- ============================================================================

-- Kterou hru token zastupuje. NULL = běžné přihlášení v Kamosféře.
-- Čte nastavení napřímo (ne auth.jwt()), aby fungovalo i v testovací náhradě.
CREATE OR REPLACE FUNCTION public.app_client_id()
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT nullif(coalesce(
    nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'client_id',
    current_setting('request.jwt.claim.client_id', true)), '');
$$;

-- --------------------------------------------------------------------------
-- Vrstva 3: token hry není plnohodnotný člen
-- --------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.member_ok()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.app_client_id() IS NULL AND EXISTS (
    SELECT 1 FROM public.member_safety
     WHERE user_id = auth.uid() AND approved AND consent_at IS NOT NULL
  );
$$;

-- --------------------------------------------------------------------------
-- Vrstva 2: token hry nevidí žádný řádek
-- --------------------------------------------------------------------------
DO $apps$
DECLARE
  t record;
BEGIN
  FOR t IN
    SELECT n.nspname, c.relname
      FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE c.relkind = 'r' AND c.relrowsecurity
       AND (n.nspname = 'public'
            OR (n.nspname = 'storage' AND c.relname = 'objects')
            OR (n.nspname = 'realtime' AND c.relname = 'messages'))
  LOOP
    BEGIN
      EXECUTE format('DROP POLICY IF EXISTS "Hry přes Kamosféru sem nesmí" ON %I.%I', t.nspname, t.relname);
      EXECUTE format(
        'CREATE POLICY "Hry přes Kamosféru sem nesmí" ON %I.%I AS RESTRICTIVE FOR ALL TO authenticated '
        'USING ((SELECT public.app_client_id()) IS NULL) WITH CHECK ((SELECT public.app_client_id()) IS NULL)',
        t.nspname, t.relname);
    EXCEPTION WHEN insufficient_privilege THEN
      -- storage/realtime patří Supabase; když na ně SQL editor nedosáhne,
      -- drží je pořád vrstva 1 (API) a 3 (brána).
      RAISE WARNING 'Pravidlo pro hry na %.% nevzniklo (chybí práva).', t.nspname, t.relname;
    END;
  END LOOP;
END
$apps$;

-- --------------------------------------------------------------------------
-- Jediné okno pro hru: přezdívka, body a kamarádi
-- --------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.hra_profil()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  uid uuid := auth.uid();
BEGIN
  IF uid IS NULL THEN
    RAISE EXCEPTION 'Nejdřív se přihlas do Kamosféry.' USING ERRCODE = 'insufficient_privilege';
  END IF;
  -- Stejná podmínka jako member_ok(), jen bez zákazu tokenu hry.
  IF NOT EXISTS (SELECT 1 FROM public.member_safety
                  WHERE user_id = uid AND approved AND consent_at IS NOT NULL) THEN
    RAISE EXCEPTION 'Najprv treba dokončiť vstup do Kamosféry (súhlas rodiča a schválenie).'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  RETURN jsonb_build_object(
    'id', uid,
    'nick', (SELECT p.username FROM public.profiles p WHERE p.user_id = uid),
    'points', coalesce((SELECT s.total_points FROM public.user_stats s WHERE s.user_id = uid), 0),
    -- Jen kamarádi potvrzení z obou stran, schválení členové a nikdo, kdo
    -- je s dítětem zablokovaný (ani jedním směrem).
    'friends', coalesce((
      SELECT jsonb_agg(jsonb_build_object('id', p.user_id, 'nick', p.username) ORDER BY p.username)
        FROM (SELECT DISTINCT CASE WHEN f.requester_id = uid THEN f.addressee_id ELSE f.requester_id END AS other
                FROM public.friendships f
               WHERE f.status = 'accepted' AND uid IN (f.requester_id, f.addressee_id)) k
        JOIN public.profiles p ON p.user_id = k.other
        JOIN public.member_safety ms ON ms.user_id = k.other AND ms.approved AND ms.consent_at IS NOT NULL
       WHERE NOT EXISTS (SELECT 1 FROM public.user_blocks b
                          WHERE (b.blocker_id = uid AND b.blocked_id = k.other)
                             OR (b.blocker_id = k.other AND b.blocked_id = uid))
    ), '[]'::jsonb)
  );
END
$$;

REVOKE ALL ON FUNCTION public.hra_profil() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.hra_profil() TO authenticated;
-- app_client_id() volá i kontrola před každým dotazem, tedy i pro nepřihlášené.
GRANT EXECUTE ON FUNCTION public.app_client_id() TO anon, authenticated, service_role;

-- --------------------------------------------------------------------------
-- Vrstva 1: API pustí token hry jen k hra_profil()
-- --------------------------------------------------------------------------
-- PostgREST tuhle funkci zavolá před každým dotazem (pgrst.db_pre_request).
-- Musí být levná: pro běžné přihlášení jen přečte jedno nastavení.
CREATE OR REPLACE FUNCTION public.hry_jen_hra_profil()
RETURNS void
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
BEGIN
  IF public.app_client_id() IS NOT NULL
     AND coalesce(current_setting('request.path', true), '') <> '/rpc/hra_profil' THEN
    RAISE EXCEPTION 'Hra přes Kamosféru smí jen do hra_profil.'
      USING ERRCODE = 'PT403', DETAIL = 'app token';
  END IF;
END
$$;
GRANT EXECUTE ON FUNCTION public.hry_jen_hra_profil() TO anon, authenticated, service_role;

DO $pre$
BEGIN
  ALTER ROLE authenticator SET pgrst.db_pre_request = 'public.hry_jen_hra_profil';
  NOTIFY pgrst, 'reload config';
EXCEPTION WHEN undefined_object OR insufficient_privilege THEN
  -- Testovací náhrada roli authenticator nemá. V ostré databázi to projde.
  RAISE WARNING 'pgrst.db_pre_request nenastaveno (%).', SQLERRM;
END
$pre$;
