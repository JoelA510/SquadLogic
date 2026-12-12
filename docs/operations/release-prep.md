[← Back to Documentation Index](../README.md)

# Release Prep Closure

**Hosted release v1.3.0 (2026-12-11)**

The [changelog](../../CHANGELOG.md) covers the changes since v1.2.0. This release PR updates the
version reported by the app and Sentry, aligns the Rust package and records the release.
It has no migration, Edge change or dependency upgrade. The Windows installer remains a
[private pilot](../changes/2026-11-28-windows-desktop.md). The
[1.2.0 checklist](https://github.com/JoelA510/SquadLogic/blob/v1.2.0/docs/operations/release-prep.md)
is historical.

## Evidence before the version change

- **Statically reviewed.** The [completion plan](../changes/2026-11-23-completion.md#gates)
  records hosted acceptance through #769 and the test audit. Owner operations remain separate.
- **Executed.** [Main at 6802814c](https://github.com/JoelA510/SquadLogic/actions/runs/47777614571)
  passed 10,633 tests with coverage, the separate performance test and 268 browser scenarios.
  The migration and Edge deployment jobs succeeded. Vercel reported that revision ready for production.
- **Executed.** [Local Supabase in CI](https://github.com/JoelA510/SquadLogic/actions/runs/47770671628)
  passed 12 scenarios, including starting the demo, scheduling practices, exporting all 128 teams
  and removing the expired copy. The [production cleanup check](https://github.com/JoelA510/SquadLogic/actions/runs/48872890024)
  passed on December 11. The live browser check reached season selection. Starting a hosted session
  and receiving a Sentry event remain unverified in this pass.

## Operator checks before tagging

1. Check the release PR against current main. Require all [merge checks](ci-cd.md), Windows
   packaging and resolved review threads. Record the exact squash commit.
2. Confirm main CI, including both deployment jobs, and a ready Vercel production deployment
   for that commit. Check the official site and demo entry in a fresh browser.
3. Publish the approved [hosted release](https://github.com/JoelA510/SquadLogic/releases)
   at that commit. Check the tag target and public notes. Keep pilot binaries private.

For a separate deployment upgrading from 1.2.0, review the [hosting guide](self-hosting.md)
and back up before upgrading. Check the Email provider settings before migration
`20261207230000`. Use the [CI migration path](ci-cd.md#database-migrations-deploy-migrations).

## Demo launch (owner checklist)

Use these steps when configuring a deployment or checking the official demo after release.

1. **Migrations.** Confirm CI applied the demo migrations starting with `20261030010000`
   and the scheduled purge is running before enabling anonymous sign-ins.
2. **Authentication.** Follow the [current Auth settings](self-hosting.md). Migration
   `20261207230000` supersedes the password trigger logic in `20261031010000`.
3. **Turnstile.** Create a Cloudflare Turnstile widget that allows the official domain. Keep its
   site key (public) and secret key.
4. **Vercel Production variables:** `VITE_DEMO_ENABLED=true`, `VITE_OFFICIAL_SITE_URL` (the
   official deployment's URL, on this project only) and `VITE_TURNSTILE_SITE_KEY` (the site key).
   Redeploy: they are read at build time. Confirm the sign-in page shows **Try the demo**.
5. **Supabase, Authentication:** enable **anonymous sign-ins**, then enable **CAPTCHA protection**
   (provider Turnstile, the secret key). **Deploy step 4 first**: CAPTCHA covers sign-in, sign-up,
   password reset and anonymous sign-in, and an app without the site key cannot send the token.
6. **Try it:** from a private window, **Try the demo**; see the timer; try to import (the notice
   opens); leave. Then confirm the purge: the demo's organization is gone within ten minutes of its
   expiry, and `select * from demo_purge_log order by ran_at desc limit 3` shows runs.
7. **Confirm the watch:** the `Demo purge health` workflow (`demo-health.yml`) has run green once
   (Actions, run it by hand with `workflow_dispatch` if no scheduled run has happened yet).

To turn off demo access, unset `VITE_DEMO_ENABLED`, redeploy and disable anonymous sign-ins.
Keep cleanup running for existing sessions.

## Rollback

If the release checks fail, hold publication. For a regression in the version change, revert the
release PR through normal review and verify the resulting deployment. That reverts the version
and documentation only. Tagging runs no migrations. Diagnose regressions in earlier changes
separately before reverting any application or database change. Keep published tags immutable.
