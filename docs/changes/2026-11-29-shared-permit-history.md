# Upload facility documents to a shared organization

Planned November 29, 2026, for the desktop client only. The owner's decision is final: **a shared
organization receives only the documents currently attached to a permit. Replacing or deleting an
attachment revokes access to its earlier bytes.** Server-side receiving and staging is the
following slice. [Offline league plan](2026-11-28-offline-league-workspaces.md) ·
[Local storage decision](../adr/0001-local-league-storage.md)

## What is true today

**Statically reviewed at `18fa08ee`.** `local_archives::permits::references` deliberately includes
every file a live permit **or its immutable history** still names — a replaced document keeps its
bytes available "for the next independent transfer". The encrypted `.squadlogic` archive needs
exactly that, and `Archive::build` enforces it: `permits::validate` refuses an archive whose
attachment list and recorded references differ.

`local_connections::transfer::confirm_push` reuses the same function
(`connected::attachment_references`) to decide what to upload, so a push today would stage every
superseded document the local history names. That is what this slice changes.

The hosted side already made its half of the decision: the staged
`desktop_core_projection` change projects a permit's `file` as the current document's name, mime,
byte length and digest, or `NULL`, and a snapshot is refused (`SLP01`) until the deployment has
verified those current objects. The organization therefore never holds a superseded document's
bytes. [Staged projection](../../supabase/migrations) (in the server slice's checkout)

## What an administrator will see

Before an upload reaches the organization, the review names each earlier document that will stay
only in this PC's encrypted league: its permit, file name, size and digest. The confirmation is
refused until the administrator acknowledges that list by name, so an upload cannot quietly leave
part of a facility's paperwork behind. A review whose list has changed since it was shown asks for
a fresh look rather than accepting the earlier acknowledgement.

The local league is unchanged by an upload: the names, bytes and history of every earlier document
stay in the profile's vault and in every encrypted export, and offline-to-offline exchange keeps
sending the whole history. After a push, a reload and a pull, the same profile still opens those
earlier documents, and the upload does not reappear as a pending change.

## The representation

The smallest shape compatible with the hosted projection, which carries only a current `file`:

- A permit record is sent exactly as it is. Its current attachment's bytes are staged.
- A history record (`saveFacilityPermit`, `setFacilityPermitFile`, and the `versions` of a nested
  `importLeagueArchive`) keeps every document reference it has, and gains
  `changes.offlineDocuments`: the digests, in order, whose bytes its holder does not keep.

`changes` is already an untyped `Value` that only named keys are read from, so an older desktop
and an older deployment both read the result unchanged, and no typed parser gains a field. Nothing
is dropped: the recipient still has each earlier document's name, type, size and digest, and the
array is what says the bytes are not available there. A record an organization never saw carries
no array, which is exactly what a local league holds.

Availability is a statement by the record that carries it, about the occurrences *it* names — never
about a digest everywhere. `permits::references` therefore skips only those occurrences, so an
archive built from an organization's records does not demand bytes it can never have, while any
other record of the league that names the same bytes still requires them. That matters: a league
can hold its own, independent history of attaching and then replacing exactly those bytes, and
subtracting the digest globally would have dropped them from its encrypted export. The local
league's own records carry no such statement at all, so its exports and offline-to-offline
exchange still carry every document.

The review's list identifies each document by the permit the history recorded — its lineage,
issuer and permit number — so a document is still named after its permit is deleted, and two files
called `Permit.pdf` are told apart by their issuer and, where even that repeats, a short digest.
The list counts the permits affected, not only the files.

## The decision, as approved

A local history record keeps its documents; the organization's copy of that record says it does
not hold them. Both describe the same change, so a **canonical comparison** decides it:
`Content::equivalent` compares two history records with that statement removed, and
`connected::same_content` and `apply::differences` both use it. It is symmetric, so neither side is
the privileged one, and a pull keeps the richer local record untouched.

Nothing else is forgiven. A current permit's own attachment, a permit identity, and an earlier
document's name, size or digest each still compare unequal, which the tests below pin.

## What was built, and what proves it

**Statically reviewed; the tests are written and Codex runs them.** Rust cannot be compiled on the
authoring workstation (the vendored OpenSSL build needs a Perl that is not installed), and this
checkout has no installed frontend dependencies, so nothing here is executed yet.

| Where | Change | Its test |
| --- | --- | --- |
| `local_archives::permits` | `history_documents` names each recorded occurrence with its permit identity; `attached_digests` says which document is current; `unavailable_digests` reads one record's own statement, which `references` applies to that record's occurrences only | `an_upload_sends_the_current_document_and_names_the_earlier_ones_it_keeps`: the shared rows reference one document, the local rows all three. `a_received_record_does_not_release_bytes_another_record_of_this_league_holds`: a received record beside an independent local attachment history still requires those bytes. `a_deleted_permit_and_two_permits_sharing_a_document_name_are_each_identified` |
| `local_archives::connected` | `shared_view` returns the rows as sent and the documents left behind, including a nested archive import's; `attached_digests` for the staging guard | the same test pins both digests, their names and sizes, and that the permit record is unchanged |
| `local_archives::model` | `Content::equivalent`, the canonical comparison | `the_shared_and_local_copies_of_one_change_compare_equal_both_ways`, with the unequal cases: a changed digest or name, a changed permit identity, a detached or replaced current attachment |
| `local_connections::transfer` | the review carries the list and a resumed review repeats it; the confirmation must name exactly those documents; only a current attachment's bytes are staged | `a_review_asks_only_about_the_documents_its_own_records_leave_behind`: an upload that touches no permit history asks nothing, and an absent, foreign or padded acknowledgement is not the expected set |
| `DesktopArchiveReview`, `DesktopLeagueSync`, `desktopSyncClient` | the documents are listed by name and size, Confirm stays disabled until they are reviewed, and the digests travel with the confirmation | `desktopLeagueSync.test.jsx`: the disabled button calls nothing, and after the acknowledgement the digests reach `confirmPush` |

`SYNC_DOCUMENTS` covers both refusals in words: a confirmation that does not match the review, and
one naming a document that is no longer the permit's current attachment — the second also stops an
operation prepared before this change from quietly uploading a superseded file.

## Risks

Losing a document from the local league or its export would be data loss, so the export's
reference-and-blob equality check (`permits::validate`) and `leagueArchiveRoundTrip` are the gate:
both must still carry every historical document, and a pull must leave local history alone. The
representation binds the next server slice — if the hosted receiver stores `offlineDocuments`
differently, the two disagree and the first push after that resends. A push, reload and pull
against a real deployment is the acceptance this slice has not had.
