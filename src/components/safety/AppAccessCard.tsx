import { useCallback, useEffect, useState } from 'react';
import { Gamepad2, Loader2 } from 'lucide-react';
import { Button } from '@/components/ui/button';
import { Card, CardContent, CardDescription, CardHeader, CardTitle } from '@/components/ui/card';
import { useToast } from '@/hooks/use-toast';
import { appGrants, revokeApp, type AppGrant } from '@/lib/oauthApps';

/**
 * Hry s přístupem: hry, do kterých se dítě přihlásilo přes Kamosféru.
 * Jedním klikem jde přístup zrušit — hra pak už nic nového nedostane.
 */
export function AppAccessCard() {
  const { toast } = useToast();
  const [apps, setApps] = useState<AppGrant[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);

  const load = useCallback(async () => {
    try {
      setApps(await appGrants());
      setFailed(false);
    } catch {
      setFailed(true);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load]);

  const revoke = async (app: AppGrant) => {
    setBusy(app.clientId);
    try {
      await revokeApp(app.clientId);
      toast({ title: `${app.name} už nemá přístup` });
      await load();
    } catch {
      toast({ title: 'Teď se to nepovedlo', description: 'Zkus to za chvíli.', variant: 'destructive' });
    } finally {
      setBusy(null);
    }
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex items-center gap-2">
          <Gamepad2 className="h-5 w-5" />
          Hry s přístupem
        </CardTitle>
        <CardDescription>
          Hry, do kterých ses přihlásil(a) přes Kamosféru. Vidí jen tvoji přezdívku, kámoše a body.
        </CardDescription>
      </CardHeader>
      <CardContent className="space-y-3">
        {failed && <p className="text-sm text-muted-foreground">Seznam se teď nepodařilo načíst.</p>}
        {!failed && apps === null && <Loader2 className="h-5 w-5 animate-spin text-primary" />}
        {apps !== null && apps.length === 0 && (
          <p className="text-sm text-muted-foreground">Zatím žádná hra.</p>
        )}
        {apps?.map((app) => (
          <div key={app.clientId} className="flex items-center justify-between gap-3">
            <span className="font-medium">{app.name}</span>
            <Button variant="outline" size="sm" disabled={busy !== null} onClick={() => revoke(app)}>
              {busy === app.clientId ? <Loader2 className="h-4 w-4 animate-spin" /> : 'Zrušit přístup'}
            </Button>
          </div>
        ))}
      </CardContent>
    </Card>
  );
}
