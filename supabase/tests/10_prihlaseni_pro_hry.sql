-- ============================================================================
-- Přihlášení přes Kamosféru pro hry: token hry vidí jen hra_profil().
--
--   h1 Ema   — přihlašuje se do hry
--   h2 Filip — kamarád (potvrzený)
--   h3 Gábi  — jen čekající žádost, kamarád NENÍ
--   h4 Hugo  — kamarád, ale Ema ho zablokovala
--   h5 Ivo   — kamarád, ale ještě neschválený člen
-- Spouští se po 09_fixes.sql — používá `chk`.
-- ============================================================================
\set ON_ERROR_STOP on
\pset pager off

-- SQL jako dítě; _app = token hry (client_id), NULL = běžné přihlášení.
CREATE OR REPLACE FUNCTION jako_hra(_uid uuid, _app text, _sql text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE res jsonb;
BEGIN
  PERFORM set_config('request.jwt.claim.sub', _uid::text, true);
  PERFORM set_config('request.jwt.claim.client_id', coalesce(_app, ''), true);
  SET LOCAL ROLE authenticated;
  BEGIN
    EXECUTE _sql INTO res;
  EXCEPTION WHEN OTHERS THEN
    RESET ROLE;
    PERFORM set_config('request.jwt.claim.client_id', '', true);
    RAISE;
  END;
  RESET ROLE;
  PERFORM set_config('request.jwt.claim.client_id', '', true);
  RETURN res;
END $$;

CREATE OR REPLACE FUNCTION jako_hra_chyba(_uid uuid, _app text, _sql text) RETURNS text LANGUAGE plpgsql AS $$
BEGIN
  PERFORM jako_hra(_uid, _app, _sql);
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLERRM;
END $$;

INSERT INTO auth.users (id, email, raw_user_meta_data)
SELECT ('ab000000-0000-0000-0000-00000000000' || g)::uuid, 'hra' || g || '@test.local',
       jsonb_build_object('username', (ARRAY['ema', 'filip', 'gabi', 'hugo', 'ivo'])[g], 'full_name', 'Skutečné Jméno ' || g)
  FROM generate_series(1, 5) g;
UPDATE public.member_safety SET approved = true, consent_at = now()
 WHERE user_id::text LIKE 'ab000000-%' AND user_id <> 'ab000000-0000-0000-0000-000000000005';
INSERT INTO public.friendships (requester_id, addressee_id, status) VALUES
  ('ab000000-0000-0000-0000-000000000001', 'ab000000-0000-0000-0000-000000000002', 'accepted'),
  ('ab000000-0000-0000-0000-000000000003', 'ab000000-0000-0000-0000-000000000001', 'pending'),
  ('ab000000-0000-0000-0000-000000000004', 'ab000000-0000-0000-0000-000000000001', 'accepted'),
  ('ab000000-0000-0000-0000-000000000001', 'ab000000-0000-0000-0000-000000000005', 'accepted');
INSERT INTO public.user_blocks (blocker_id, blocked_id)
VALUES ('ab000000-0000-0000-0000-000000000001', 'ab000000-0000-0000-0000-000000000004');
INSERT INTO public.user_stats (user_id, total_points) VALUES ('ab000000-0000-0000-0000-000000000001', 120)
ON CONFLICT (user_id) DO UPDATE SET total_points = 120;

\echo ''
\echo '--- G1. hra_profil: přezdívka, body a jen potvrzení kamarádi ---'
DO $$
DECLARE
  ema uuid := 'ab000000-0000-0000-0000-000000000001';
  j jsonb;
BEGIN
  j := jako_hra(ema, 'hlubina-test', 'SELECT public.hra_profil()');
  PERFORM chk('přezdívka', j->>'nick' = 'ema', true);
  PERFORM chk('body', (j->>'points')::int = 120, true);
  PERFORM chk('kamarád Filip je v seznamu',
    j->'friends' @> '[{"nick": "filip"}]'::jsonb, true);
  PERFORM chk('jen jeden kamarád (bez čekající žádosti, zablokovaného a neschváleného)',
    jsonb_array_length(j->'friends') = 1, true);
  PERFORM chk('žádné jméno ani e-mail', j::text !~* 'Skutečné|@test\.local|full_name|email', true);
  PERFORM chk('funguje i pro běžné přihlášení',
    jako_hra(ema, NULL, 'SELECT public.hra_profil()')->>'nick' = 'ema', true);
  PERFORM chk('neschválený člen hra_profil nedostane',
    jako_hra_chyba('ab000000-0000-0000-0000-000000000005', 'hlubina-test', 'SELECT public.hra_profil()') IS NOT NULL, true);
END $$;

\echo ''
\echo '--- G2. Token hry nevidí nic jiného ---'
DO $$
DECLARE
  ema uuid := 'ab000000-0000-0000-0000-000000000001';
BEGIN
  PERFORM chk('běžné přihlášení vidí svůj profil',
    (jako_hra(ema, NULL, 'SELECT to_jsonb(count(*)) FROM public.profiles WHERE user_id = auth.uid()'))::int = 1, true);
  PERFORM chk('token hry nevidí ani vlastní profil (jméno)',
    (jako_hra(ema, 'hlubina-test', 'SELECT to_jsonb(count(*)) FROM public.profiles'))::int = 0, true);
  PERFORM chk('token hry nevidí kamarádství napřímo',
    (jako_hra(ema, 'hlubina-test', 'SELECT to_jsonb(count(*)) FROM public.friendships'))::int = 0, true);
  PERFORM chk('token hry nevidí body napřímo',
    (jako_hra(ema, 'hlubina-test', 'SELECT to_jsonb(count(*)) FROM public.user_stats'))::int = 0, true);
  PERFORM chk('token hry nezapíše příspěvek',
    jako_hra_chyba(ema, 'hlubina-test',
      'INSERT INTO public.posts (user_id, content) VALUES (auth.uid(), ''ahoj'') RETURNING to_jsonb(id)') IS NOT NULL, true);
  PERFORM chk('pro token hry není plnohodnotný člen (brána funkcí)',
    (jako_hra(ema, 'hlubina-test', 'SELECT to_jsonb(public.member_ok())'))::boolean, false);
  PERFORM chk('běžné přihlášení je pořád člen',
    (jako_hra(ema, NULL, 'SELECT to_jsonb(public.member_ok())'))::boolean, true);
END $$;

\echo ''
\echo '--- G3. Kontrola před dotazem na API ---'
DO $$
DECLARE
  ema uuid := 'ab000000-0000-0000-0000-000000000001';
BEGIN
  PERFORM set_config('request.path', '/rest/v1/messages', true);
  PERFORM chk('token hry jinam než do hra_profil neprojde',
    jako_hra_chyba(ema, 'hlubina-test', 'SELECT to_jsonb(public.hry_jen_hra_profil())') IS NOT NULL, true);
  PERFORM chk('běžné přihlášení projde',
    jako_hra_chyba(ema, NULL, 'SELECT to_jsonb(public.hry_jen_hra_profil())') IS NULL, true);
  PERFORM set_config('request.path', '/rpc/hra_profil', true);
  PERFORM chk('token hry do hra_profil projde',
    jako_hra_chyba(ema, 'hlubina-test', 'SELECT to_jsonb(public.hry_jen_hra_profil())') IS NULL, true);
  PERFORM set_config('request.path', '', true);
END $$;

DROP FUNCTION jako_hra_chyba(uuid, text, text);
DROP FUNCTION jako_hra(uuid, text, text);

\echo ''
\echo '=== Přihlášení pro hry: všechny kontroly prošly ==='
