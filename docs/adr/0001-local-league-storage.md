# 0001. Authorize a disconnected league store in the Windows app

Accepted by the repository owner on November 28, 2026. Applies to the local Windows application boundary. [Offline product and acceptance plan](../changes/2026-11-28-offline-league-workspaces.md)

## Context

AGENTS.md §2 requires Supabase row-level security for all access. A league administrator now needs first use, season-long edits and portable transfers on disconnected PCs. The released online architecture gives the WebView a hosted session and uses server RPCs for domain persistence. The practice optimizer also requires a verified snapshot of current league inputs.

## Decision

Permit an encrypted SQLite store on the device behind a bundled, trusted desktop interface. Authorize every read and write against the unlocked local profile and its league privileges. Enforce the same transaction, validation and history contracts as the hosted application. Scope connected sessions separately by profile, deployment and organization. Apply normal Supabase RLS, membership and RPC checks to every shared request, including overrides and restores. Limit native commands to the local bundled interface.

## Alternatives and consequences

Application-managed PostgreSQL could reuse more SQL, but the installer would also need local identity, object storage, server lifecycle and services equivalent to the Edge writes. Revisit that option if the first SQLite parity trial cannot preserve the real roster, practice or game contracts. Shipping the Supabase CLI and Docker adds administrator-managed infrastructure to each volunteer's PC. The development mock uses browser session storage and lacks production transaction and authorization guarantees.

SQLite reduces operating requirements and introduces a second persistence implementation to maintain. Use a maintained encrypted distribution with a reviewed Windows dependency and license, a separate key per protected vault, and recovery through a portable archive. OS-protected secrets alone cannot provide independent PIN protection for two app profiles under one Windows login. A password provides stronger protection against offline guessing than a short PIN. [SQLCipher design](https://www.zetetic.net/sqlcipher/design/) · [Windows current-user data protection](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata)

## Verification

Block networking and stop the QA backend before a fresh install. Verify independent local users, durable updates and the full season workbook. Run the hosted and local contract suites on the same synthetic inputs. Test cross-profile denial, connection revocation, two-device conflicts and archive restoration on another machine. Qualify a compatible personal deployment independently. A successful installer lifecycle alone qualifies the installer.
