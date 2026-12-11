import { supabase } from '@/integrations/supabase/client';

/**
 * Hry, které se přihlašují přes Kamosféru (Supabase OAuth 2.1 Server).
 * Stránka souhlasu je pages/OauthSouhlas.tsx, ochrana dat v migraci
 * 20261210100000_prihlaseni_pro_hry.sql.
 */

/** Kam si stránka souhlasu schová rozdělanou žádost, když přihlášení odvede jinam (Google). */
export const PENDING_CONSENT_KEY = 'kamosfera-souhlas';

export interface AppGrant {
  clientId: string;
  name: string;
}

/** Hry, kterým dítě povolilo přístup. */
export async function appGrants(): Promise<AppGrant[]> {
  const { data, error } = await supabase.auth.oauth.listGrants();
  if (error) throw error;
  return (data ?? [])
    .filter((g) => typeof g?.client?.id === 'string')
    .map((g) => ({ clientId: g.client.id, name: g.client.name?.trim() || 'Hra' }));
}

/** Zrušit hře přístup. Supabase smaže její tokeny pro tohle dítě. */
export async function revokeApp(clientId: string): Promise<void> {
  const { error } = await supabase.auth.oauth.revokeGrant({ clientId });
  if (error) throw error;
}
