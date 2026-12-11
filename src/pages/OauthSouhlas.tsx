import { useEffect, useState } from 'react';
import { useSearchParams } from 'react-router-dom';
import { Check, Gamepad2, Loader2, Star, Users, X } from 'lucide-react';
import { supabase } from '@/integrations/supabase/client';
import { useAuth } from '@/hooks/useAuth';
import { AuthModal } from '@/components/auth/AuthModal';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { PENDING_CONSENT_KEY } from '@/lib/oauthApps';

/**
 * Hra chce, aby se dítě přihlásilo přes Kamosféru (Supabase OAuth 2.1 Server).
 *
 * Supabase sem pošle dítě s `authorization_id`. Tady se (když je potřeba)
 * přihlásí a samo rozhodne: Povolit, nebo Zamítnout. Teprve pak dostane hra
 * jednorázový kód, který si vymění za token.
 *
 * Co token hře otevře, nehlídá tahle stránka, ale databáze: token hry smí
 * jen do `hra_profil()` (přezdívka, body, potvrzení kamarádi). Viz migrace
 * 20261210100000_prihlaseni_pro_hry.sql. Proto tu slibujeme přesně tohle.
 */


type Details = { client?: { name?: string } };
const oauth = () => supabase.auth.oauth;

/** Jen https adresy (a localhost při vývoji) — nic jiného prohlížeč neotevře. */
function safeRedirect(url: string | undefined): string | null {
  if (!url) return null;
  try {
    const u = new URL(url);
    if (u.protocol === 'https:' || (u.protocol === 'http:' && u.hostname === 'localhost')) return u.toString();
  } catch {
    /* špatná adresa */
  }
  return null;
}

const OauthSouhlas = () => {
  const { user, loading } = useAuth();
  const [params] = useSearchParams();
  const authorizationId = params.get('authorization_id') ?? '';
  const [details, setDetails] = useState<Details | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [showLogin, setShowLogin] = useState(false);

  // Kdyby přihlášení (Google) vrátilo dítě na úvodní stránku, Index ho pošle zpátky sem.
  useEffect(() => {
    if (!authorizationId) return;
    try {
      if (user) sessionStorage.removeItem(PENDING_CONSENT_KEY);
      else sessionStorage.setItem(PENDING_CONSENT_KEY, authorizationId);
    } catch {
      /* bez úložiště nic */
    }
  }, [authorizationId, user]);

  useEffect(() => {
    if (!user || !authorizationId) return;
    let alive = true;
    oauth()
      .getAuthorizationDetails(authorizationId)
      .then(({ data, error: err }) => {
        if (!alive) return;
        if (err || !data) {
          setError('Tahle žádost už neplatí. Vrať se do hry a zkus to znovu.');
          return;
        }
        // Už jednou povoleno: Supabase rovnou dává zpáteční adresu do hry.
        if (data.redirect_url) {
          const back = safeRedirect(data.redirect_url);
          if (back) window.location.assign(back);
          else setError('Hra má špatnou zpáteční adresu.');
          return;
        }
        setDetails(data);
      })
      .catch(() => alive && setError('Teď se to nepovedlo. Zkus to za chvíli.'));
    return () => {
      alive = false;
    };
  }, [user, authorizationId]);

  const decide = async (allow: boolean) => {
    setBusy(true);
    // Přesměrování dělá stránka sama až po kontrole adresy (safeRedirect).
    const opts = { skipBrowserRedirect: true };
    const { data, error: err } = allow
      ? await oauth().approveAuthorization(authorizationId, opts)
      : await oauth().denyAuthorization(authorizationId, opts);
    const back = safeRedirect(data?.redirect_url);
    if (err || !back) {
      setBusy(false);
      setError('Teď se to nepovedlo. Zkus to za chvíli.');
      return;
    }
    window.location.assign(back);
  };

  const name = details?.client?.name?.trim() || 'Hra';

  let body;
  if (!authorizationId) {
    body = <p className="text-muted-foreground">Sem se chodí jen z tlačítka „Přihlásit přes Kamosféru“ ve hře.</p>;
  } else if (error) {
    body = <p className="text-destructive">{error}</p>;
  } else if (loading || (user && !details)) {
    body = <Loader2 className="mx-auto h-8 w-8 animate-spin text-primary" />;
  } else if (!user) {
    body = (
      <div className="space-y-4 text-center">
        <p className="text-muted-foreground">Nejdřív se přihlas do Kamosféry. Pak uvidíš, co hra chce.</p>
        <Button size="lg" onClick={() => setShowLogin(true)}>Přihlásit se</Button>
        <AuthModal open={showLogin} onOpenChange={setShowLogin} defaultTab="login" />
      </div>
    );
  } else {
    body = (
      <div className="space-y-5">
        <p>
          <strong>{name}</strong> chce, aby ses do ní přihlásil(a) přes Kamosféru. Hra uvidí jen:
        </p>
        <ul className="space-y-2">
          <li className="flex items-center gap-2"><Gamepad2 className="h-5 w-5 text-primary" />tvoji přezdívku</li>
          <li className="flex items-center gap-2"><Users className="h-5 w-5 text-primary" />přezdívky tvých kámošů</li>
          <li className="flex items-center gap-2"><Star className="h-5 w-5 text-primary" />tvoje body</li>
        </ul>
        <p className="text-sm text-muted-foreground">
          Nikdy tvůj e-mail, jméno, zprávy ani příspěvky. Přístup můžeš kdykoli zrušit
          v Nastavení → Hry s přístupem.
        </p>
        <div className="flex flex-col gap-2 sm:flex-row">
          <Button className="flex-1 gap-2" size="lg" disabled={busy} onClick={() => decide(true)}>
            {busy ? <Loader2 className="h-5 w-5 animate-spin" /> : <Check className="h-5 w-5" />}
            Povolit
          </Button>
          <Button className="flex-1 gap-2" size="lg" variant="outline" disabled={busy} onClick={() => decide(false)}>
            <X className="h-5 w-5" />
            Zamítnout
          </Button>
        </div>
      </div>
    );
  }

  return (
    <div className="flex min-h-screen items-center justify-center bg-background p-4">
      <Card className="w-full max-w-md">
        <CardHeader>
          <CardTitle>Přihlášení přes Kamosféru</CardTitle>
          <CardDescription>Ty rozhoduješ, co hra uvidí.</CardDescription>
        </CardHeader>
        <CardContent>{body}</CardContent>
      </Card>
    </div>
  );
};

export default OauthSouhlas;
