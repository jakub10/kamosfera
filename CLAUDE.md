# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Kamosféra (https://kamosfera.online) — a social network for CZ/SK kids (~11 years). Owner: Jakub (11) with his dad Miloš (non-coder; talk to him in Slovak, click-by-click, no jargon). **The whole UI is Czech** (decided 2026-10-03; sk/en locale files cover only the menu, so there is no language switcher — keep it that way). Code comments are mixed Slovak/Czech.

Stack: Vite + React 18 + TypeScript + Tailwind + shadcn/ui, Supabase (Postgres + RLS, Auth, Storage, Realtime, Deno Edge Functions), hosted on Vercel (`npm ci`, SPA rewrite in `vercel.json`).

## Commands

```bash
npm run dev            # Vite dev server
npm run build          # vite build + SSR prerender of the landing page (scripts/prerender.mjs)
npm run lint           # eslint (warnings are tolerated, errors are not)
npx tsc --noEmit -p tsconfig.app.json   # type check
npm test               # vitest run (all)
npx vitest run src/test/messageGuard.test.ts   # single test file
```

Database tests run in plain PostgreSQL 16 (no Docker/Supabase CLI) — see `supabase/tests/README.md`:

```bash
createdb kt && psql -d kt -f supabase/tests/00_supabase_shim.sql
for f in supabase/migrations/*.sql; do psql -d kt -q -v ON_ERROR_STOP=1 -f "$f"; done
psql -d kt -v ON_ERROR_STOP=1 -f supabase/tests/07_child_safety.sql   # files 01..11, in order
```

Tests use helpers defined in earlier files (`chk` in 01, `ako`/`ako_chyba` = run SQL as a user in 07), so run them in numeric order on one DB. CI (`.github/workflows/ci.yml`) runs lint, typecheck, vitest, build and every DB test; a new test file must be added there.

## Deployment reality

Miloš deploys by hand: migrations are pasted into **Supabase → SQL Editor**, Edge Functions are pasted into the dashboard editor. Consequences:
- Migrations must be idempotent-ish (`CREATE OR REPLACE`, `IF NOT EXISTS`) and runnable in one paste.
- Edge Functions are single files with no imports where possible (`ai-moderation`, `message-guard`); `ai-chat`/`groq-chat` share `supabase/functions/_shared/groq-chat.ts`. Functions export pure helpers and guard `Deno.serve` behind `globalThis.Deno` so vitest can import them. They verify auth themselves (`verify_jwt = false`) and must work with both legacy JWT keys and new `sb_publishable_`/`sb_secret_` keys.
- Prefer SQL `SECURITY DEFINER` RPCs over Edge Functions for app logic (roles, read receipts, bug reports all moved into the DB for this reason).
- Production Supabase project ref: `zwgvspvgtfpjoolvvfxc`. The Supabase MCP connector usually cannot see it; don't assume DB access.
- The GitHub repo is **public** — never put children's data into issues/commits.

## Architecture: the database is the authority

All child-safety rules live in Postgres; the UI only mirrors them. Key pieces (`supabase/migrations/20261001100000_child_safety.sql` and later):

- **Membership gate:** `member_safety(user_id, approved, consent_at, consent_name, onboarded_at)`. A full member = `approved AND consent_at IS NOT NULL` (`member_ok()`, `require_member()`). Every RLS table has a RESTRICTIVE policy "Len plnohodnotní členovia". Pre-existing accounts were grandfathered (`consent_name = 'původní člen'`).
- **Gated functions:** originals are renamed `<fn>__ungated`; a SQL wrapper with the public name calls `require_member()` / `require_awake()` first. Keep this pattern when editing those functions.
- **Night mode** 22:00–6:30 Europe/Prague (`is_night()`), restrictive INSERT policies on messages etc.
- **Guardian (důvěrník):** an adult *without an account*, reached via long-token pages (`/dovernik/<token>`); signals in `guardian_signals`. Parent consent page `/suhlas/<token>` (anon RPC).
- **Roles:** `user_roles` (`app_role`: user, vip, vip_pro_max, creator). No direct inserts (RLS `false` + trigger); granted only via `admin_set_role` / `activate_role_code`. `creator` = admin.
- **Bans:** `banned_users` (`is_user_banned()`), managed in Creator panel.
- **AI message guard:** `message-guard` Edge Function (Liquid AI System One) issues a short-lived "ticket" in `message_checks`; when `app_settings.message_guard` is on, RESTRICTIVE policies refuse messages/group messages/first-contact without a matching ticket. Only text goes to Liquid AI, only md5 + scores are stored.
- Sent messages are immutable (`content` locked by trigger); read receipts via `mark_conversation_read`.
- Rules shared by UI and DB (first-message length, links, nicknames) are in `src/lib/safety.ts` **and** in migrations — change both.

Frontend: `src/App.tsx` routes everything through `SafetyGate` (onboarding / consent QR / waiting / night screens). Global dialogs mounted once in App: `BugReportDialog`, `GuardConfirmDialog` (opened via window events). Games: `src/games/*` (Pevnost — deterministic engine with server-verified replays; Hvězdná hlídka — rules run entirely in PL/pgSQL `hh_*` functions, client only renders `hh_view`). `src/integrations/supabase/types.ts` is hand-maintained and incomplete; newer RPCs are called via `(supabase.rpc as any)`.

Bug reports: in-app "Nahlásit chybu" → `bug_reports` → Creator panel → prefilled GitHub issue (label `bug`). "Look at bugs on GitHub" means read open issues of `jakub10/kamosfera`.

## OAuth / Sign in with Kamosféra

**Status: planned, not implemented.** Kamosféra is to become the only identity provider for kids' games (first: Hlubina 7) via Supabase OAuth 2.1 Server (enabled in dashboard; Site URL `https://kamosfera.online`, authorization path `/oauth/consent`, dynamic client registration OFF; clients are registered by hand in the dashboard).

Intended design:
- **Consent page `/oauth/consent`:** reads `authorization_id`; not signed in → login, then back; `supabase.auth.oauth.getAuthorizationDetails()`; if already consented → redirect to `redirect_url`; gate (below) → else `denyAuthorization` with a kid-friendly Czech message; consent screen "<client> chce vědět tvou přezdívku a avatara" with "Pustit mě do hry" / "Ne"; approve/deny → `window.location.href = redirect_url`.
- **Who may get a token:** a full member (`member_ok`: approved + consent) who is not in `banned_users`. Open question: the DB has **no kid/parent flag** — adults (parents, grandparents) are ordinary grandfathered members, so "kids only" cannot be enforced until such a flag exists.
- **Custom Access Token Hook:** for tokens with a `client_id` (game clients) add only `kamo_id` (stable user id), `nickname` (`profiles.username`), `avatar_url`, `kid_approved: true`; never email, real name (`full_name`), school, age or location. The same gate runs again in the hook, so a ban or revoked approval ends game access at the next refresh. Tokens without `client_id` (normal Kamosféra login) must stay unchanged. No hook exists yet in migrations.
- OIDC (`openid` scope) needs asymmetric JWT signing keys (RS256/ES256); never rotate keys from code.
