[← Back to Documentation Index](../README.md)
---

# Self-hosting SquadLogic

> Run your own copy: a Supabase project for the database, authentication and Edge Functions, and a
> Vercel project for the web app. Both have free plans that carry a league (see "What it costs"
> below). This is the current setup reference; [`production-cutover.md`](./production-cutover.md)
> is the historical runbook of the first deployment and names that deployment's project.

You need accounts at [Supabase](https://supabase.com) and [Vercel](https://vercel.com), a clone of
this repository (a fork is fine), Node 24 (`.nvmrc`), and the
[Supabase CLI](https://supabase.com/docs/guides/local-development/cli/getting-started) at the
version CI pins (`SUPABASE_CLI_VERSION` in `.github/workflows/ci.yml`).

For a personal deployment, the owner’s fork deploys the database and Edge Functions. The desktop
client needs the public connection details in [Connect a Windows installation](#connect-a-windows-installation).
An administrator who uses only local leagues can keep the desktop disconnected.

## 1. Create the Supabase project

1. In Supabase, create a project (any region; remember the database password you choose).
2. Note the **project ref** (the subdomain of its URL), the **Project URL**, the **publishable
   (anon) key** and, separately, the **service-role (secret) key** (Settings, API).
   The service-role key bypasses Row Level Security: it goes into Edge Function secrets and
   GitHub Actions secrets only, **never into a `VITE_` variable** (a build refuses it there).

## 2. Configure your fork’s deployment

Select a reviewed SquadLogic release in your own fork. In GitHub’s `production` environment,
configure `SUPABASE_PROJECT_ID`, `SUPABASE_ACCESS_TOKEN` and `SUPABASE_DB_PASSWORD` for your new
project. Also set `SUPABASE_PROJECT_ID` and `SUPABASE_ACCESS_TOKEN` as repository secrets in your
fork. The regular **Deploy Edge Functions** job reads repository secrets and the database job
uses the `production` environment. Keep the project ref and token consistent across both. The
repository’s normal deployment runs on a push to `main`. The desktop receives only public client settings.
[Production CI jobs](./ci-cd.md#database-migrations-deploy-migrations) ·
[Supabase deployment environments](https://supabase.com/docs/guides/deployment/managing-environments)

## 3. Bootstrap an empty project through your fork

Complete the first deployment before inviting users or opening public sign-up. In your fork,
copy [the initial bootstrap workflow](./examples/bootstrap-personal-project.yml) into
`.github/workflows/bootstrap-personal-project.yml`. Review the commit against the selected release.
From the default branch, run **Bootstrap an empty personal SquadLogic project** and enter your exact
project ref. The job compares it to the configured destination and checks out the reviewed branch.

The job checks for an empty application catalog, account list, Storage inventory and migration
ledger. It compares the dry run with every tracked migration in the release, applies them in order,
checks that none remain pending, and deploys the Edge Functions. Check both final commands in the
job before proceeding. The migrations create the private `facility-permits` bucket and its
organization-scoped policies. Remove the one-time workflow from your fork once it succeeds.

An empty-ledger refusal from ordinary deployment is expected on a new project. Raising
`MAX_PENDING_MIGRATIONS` does not initialize it. If the initial bootstrap reports an existing
table, unknown schema, user, bucket or ledger entry, choose a genuinely unused project. A partial
deployment needs its migration history reconciled before any retry. [Migration deployment guard](./ci-cd.md#database-migrations-deploy-migrations)

If the project already holds objects that did not come from these migrations, stop and read
[`schema-drift-2026-10.md`](./schema-drift-2026-10.md) and
[`migration-ledger-normalisation.md`](./migration-ledger-normalisation.md) first.

## 4. Verify Edge Functions and project settings

The bootstrap and subsequent normal deployment deploy every function in `supabase/functions/` with the `verify_jwt` setting that
`supabase/config.toml` gives it (`auto-scheduler`, `calendar-feed`, `fairness-scoring`,
`game-persistence`, `import-validation`, `practice-persistence`, `team-persistence`). Supabase
injects `SUPABASE_URL`, `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` into every function.
The optional secrets (`BETTERSTACK_SOURCE_TOKEN`, the `*_PERSISTENCE_ALLOWED_ROLES` lists) are in
[`ENVIRONMENT.md`](./ENVIRONMENT.md#supabase-edge-functions); set one with
`supabase secrets set NAME=value --project-ref <project-ref>`.

## 5. Allow the app to reach your project

`vercel.json` sets the production Content-Security-Policy, and its `connect-src` names one Supabase
project by ref. In your copy, replace that ref with yours (both the `https://` and the `wss://`
entries) in `vercel.json` and in the policy block of [`docs/security/csp.md`](../security/csp.md);
`tests/cspPolicy.test.js` holds the two together. Leave the other origins as they are.

In Supabase, Authentication, URL Configuration: set the **Site URL** to your Vercel production URL and
add it (and any preview URL pattern you use) to the redirect allow-list, so confirmation and
password-reset links return to your app.

## 6. Deploy the web app on Vercel

1. Import the repository into Vercel as a new project. `vercel.json` already sets the framework,
   the build command (`npm run frontend:build`), the install command (`npm ci`) and the output
   directory, so nothing needs changing in the build settings.
2. Set the environment variables (Production, and Preview if you use previews):

   | Variable | Value |
   | --- | --- |
   | `VITE_SUPABASE_URL` | the Project URL |
   | `VITE_SUPABASE_ANON_KEY` | the publishable (anon) key |
   | `VITE_SENTRY_DSN` | optional; unset turns Sentry off |

   Do **not** set `VITE_USE_MOCK_SUPABASE`. A production build without the first two fails, naming
   the missing one. Every variable and its rules: [`ENVIRONMENT.md`](./ENVIRONMENT.md).
3. Deploy. Sign up on the new site, then create your organization (the first user becomes its
   admin).

## 7. Turn on the demo (optional)

The demo gives a visitor a private, 30-minute copy of a ready-made league, with no account. It is off
unless you turn it on, and a deployment that does not shows nothing of it. To offer it:

1. **Make sure the demo migrations are applied** (step 3; `20261030010000_demo_sessions.sql` and
   `20261031010000_anonymous_signups_skip_password_check.sql` are part of the directory). The
   second keeps an anonymous sign-in from the password-length check on `auth.users` (an anonymous
   user has no password); every other sign-up and every password change is still checked. It replaces
   the check function only if its text is one it knows, and aborts otherwise. The app's demo entry
   asks the visitor for a fall or a spring season and calls `start_demo_session(p_season)`, which
   `20261114010000_demo_season_choice.sql` adds: apply it before you deploy that app. The fall's dates (the Monday on or after 17 August to 31 October) are `20261115010000_demo_fall_window.sql`, which replaces only the season rule: apply it before the app too, or the entry page names dates the database does not use until it lands.
2. **Enable anonymous sign-ins**: Supabase, Authentication, Sign In / Providers, "Allow anonymous
   sign-ins".
3. **Protect it with CAPTCHA** (strongly advised: the endpoint is public). Create a Cloudflare
   Turnstile widget that allows your site's domain, then in Supabase, Authentication, Attack Protection,
   enable CAPTCHA protection with provider Turnstile and its **secret key**. This setting covers
   sign-in, sign-up, password reset and anonymous sign-in alike, so deploy the app with the site key
   (next step) **before** you enable it, or sign-in will ask for a token the app cannot send.
4. **Set the demo variables in Vercel** and redeploy (they are read at build time):

   | Variable | Value |
   | --- | --- |
   | `VITE_DEMO_ENABLED` | `true` |
   | `VITE_TURNSTILE_SITE_KEY` | the Turnstile **site** key (public); unset with CAPTCHA off |
   | `VITE_OFFICIAL_SITE_URL` | leave unset. Only the official hosted deployment sets it, so its demo's import notice can point visitors there |

5. **Check the purge is scheduled**: `select jobname, schedule from cron.job;` lists
   `purge-expired-demos` every 10 minutes. The repository's `demo-health.yml` workflow (secrets
   `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY`) reads `demo_health()` hourly and opens an issue
   when the purge stops; copy it if you want the same watch.

At most 10 demos run at once (a visitor at the cap is told to try again in a few minutes). One demo
takes about 1.4 MiB of database (measured with indexes, D3); the cap bounds the demo's whole
footprint to a few tens of MiB.

To turn it off again: unset `VITE_DEMO_ENABLED` and redeploy (the entry point disappears), then
disable anonymous sign-ins. The full rollback, including the database, is in
[`docs/changes/2026-10-22-demo-mode.md`](../changes/2026-10-22-demo-mode.md), "Risks and rollback".

## Connect a Windows installation

The deployment owner supplies three public values through a trusted channel.

| Value | Where to find it |
| --- | --- |
| Project API origin | Supabase project settings, for example `https://<project-ref>.supabase.co` |
| Public key | The same project's publishable key or legacy `anon` key |
| Authentication website origin | The operator's HTTPS SquadLogic website from steps 5–6 |

In Supabase Authentication, enable the OAuth server and set the authorization path to
`/desktop/authorize` on this site's origin. Register **SquadLogic Desktop** as a **public** OAuth
client with the single callback `http://127.0.0.1:47963/desktop/callback`. This callback belongs
in the OAuth client's own redirect URI list. The system browser handles consent. The desktop
uses a one-time authorization code with S256 PKCE and requests the `email` scope. It uses
the access token to verify the signed-in account and its organization memberships. Checking
**Remember this sign-in** saves the refresh token for that local profile. Leave dynamic
registration off.
[Configure a Supabase OAuth public client](https://supabase.com/docs/guides/auth/oauth-server/getting-started)

Before testing an AppContainer build, deploy the matching desktop consent page.
Keep the same public client and callback. For an isolated sign-in, the page
checks the provider response and asks Windows to return to SquadLogic. Allow
the browser to open SquadLogic only for a connection you started. If the
request expires, cancel it in the desktop app and start again. The direct
installer continues to receive the browser return on the local port.

The bundled `frontend/public/.well-known/squadlogic-desktop.json` identifies the official service.
For a personal deployment, replace that file with your own descriptor. Use your project’s API
origin and the UUID of the public client you registered in that project. Deploy the file alongside
the consent route and serve it over HTTPS with the `application/json` media type.

```json
{
  "product": "SquadLogic",
  "apiOrigin": "https://your-project-ref.supabase.co",
  "clientId": "00000000-0000-4000-8000-000000000001"
}
```

The desktop’s official connection requires the site's public `publicKey` here so users can
connect with a sign-in. A personal deployment may include the same field. Use the exact
publishable key or legacy anon key for that API origin. The desktop checks it against a key entered
by the operator. A service-role or secret key is invalid.

Set `SQUADLOGIC_PROJECT_URL`, `SQUADLOGIC_PROJECT_PUBLIC_KEY` and `SQUADLOGIC_AUTH_ORIGIN` in the
current shell and run `node scripts/desktop/check-personal-deployment.mjs` from this release.
The check verifies the address and requests `desktop_sync_capabilities()` at that API origin.
This release requires exactly desktop protocol 1, cloud snapshot envelope 1 and typed archive
schema 16, which carries native league, schedule, history and facility-attachment records.
Other versions stop at setup before sign-in or transfer. The checker also requires
`organization_snapshot`, `reviewed_apply` and `version_restore`. A 404 calls for checking the release,
migrations and Data API schema cache. A 401 or 403 calls for checking the public key and the
function’s public execute permission. The checker also verifies the website's public descriptor
without sending the project key to that website. Earlier web deployments can function normally while this check
reports missing desktop support.

On a compatible desktop release, select **Add deployment**, enter those values and complete sign-in
on the operator’s HTTPS website. Use an account confirmed by this project's auth provider. Its
organization creation flow gives the creator an admin membership and creates the first season.
Other users need their own destination membership. Permit private downloads and a test as a second
member of a different organization give the operator two independent checks of access. Configure
the exact approved authentication return URL required by your release, the account-confirmation
flow and `/auth/reset-password`. Configure the site's CAPTCHA keys and outbound mail provider
before testing invite and recovery links. [Supabase redirect configuration](https://supabase.com/docs/guides/auth/redirect-urls)

## Manage desktop access

**Forget sign-in** in SquadLogic Desktop removes the saved sign-in for the selected local
profile. To revoke this account’s desktop access across devices, choose **Manage desktop
access in browser**. Sign in to the deployment website using the same account, review the
scope, and confirm. The website checks the grant again after revocation. Other accounts
keep their grants, and existing offline copies stay on their devices.

## Transfer one league

On releases supporting encrypted league transfer and synchronization, verify the source, destination
and archive schema in the desktop first. Export from the source using a separate export
passphrase. Deliver the encrypted file privately and send the passphrase through a separate channel.
Keep a recovery copy outside the installed application directory. On the destination, create or
choose its own organization, sign in there and review the import, including its league, seasons,
records, attachments and changes to existing data. Confirm the intended operation. Give any other
administrators their destination memberships separately and issue fresh sharing links.

Reopen both leagues after import. Compare the two season rosters, dated schedules, scores, history
and relationships, and open a synthetic facility permit to verify that its actual bytes transferred.
Disconnect the destination, make a recognizable change, then reconnect and review the pending
changes before confirming. Keep the source until the destination administrator has verified it.
These steps require the compatible transfer and sync release identified by the check above.

The provider's database backup serves whole-project recovery. Stored file bytes need their own
backup and restore test, because a database backup includes Storage metadata only.
[Supabase database and Storage backups](https://supabase.com/docs/guides/platform/backups)

## What it costs

On the free plans: Supabase Free (500 MB database, 50,000 monthly active users, a project paused
after a week of inactivity, so keep a scheduled ping, as `ci.yml`'s keep-alive does) and Vercel
Hobby. [`ci-cd.md`](./ci-cd.md#free-tier-budgets) records the limits that have bitten.

## Updating

Merge the new reviewed release to your fork’s `main`. Check that **Deploy Database Migrations**
and **Deploy Edge Functions** both ran successfully with the expected project ref and that your
website redeployed. Run the desktop connection check again. A release that needs a different order
says so in its changelog entry.

## Password changes and recovery

In Authentication → Sign In / Providers → Email, set the minimum password length to 12
and enable both **Require current password when updating** and **Secure password change**.
Verify the minimum before applying migration 20261207230000. Auth enforces it when it
receives the password. The database stores the resulting hash. For a self-managed Auth
service, enable `GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_CURRENT_PASSWORD` alongside
`GOTRUE_SECURITY_UPDATE_PASSWORD_REQUIRE_REAUTHENTICATION`. Confirm that recovery emails
reach the intended mailbox and return to the deployed site's reset-password page.
