# Transfer four ordinary season edits to a connected organization

November 29, 2026. Implements part of the owner-approved
[offline league workspaces plan](2026-11-28-offline-league-workspaces.md) — the "Organization
sync on the server" section, which promises that an administrator can "review competing edits to
the supported records" on an existing league, and that "a missing original scheduling run or an
unavailable record format produces a named refusal before the transfer alters the organization".
No separate approval is required for this scope (owner, November 29, 2026).

## The defect

On a populated organization the reviewed transfer refused four ordinary offline edits with
`0A000 This record requires a compatible typed sync operation. No changes were staged.`, while a
player rating change and a team rename passed. Fully validated by the owner against the ordered
desktop migrations; reproduced statically here by reading the refusal site.

| Offline edit | Portable record | Before |
| --- | --- | --- |
| `lastDate` of an unlocked practice series | `schedule` with `data.entry='practice'` | refused |
| Locking a practice series | the same record's `data.locked` | refused |
| Correcting a coach's `fullName` | `coach`, `data.fullName` | refused |
| A division's `rosterLimits.targetTeamSize` | `division`, `rosterLimits` | refused |
| A player's `rating` (control) | `player` | passes |
| A team rename (control) | `team` | passes |

`desktop_preview_organization_changes` admits a record into a review only when, outside a first
whole-league adoption, it satisfies one of `desktop_valid_sync_team`,
`desktop_valid_team_history`, `desktop_valid_family_record`, `desktop_valid_game_record`, or (since
`20261207070000`) the player and enrollment-history shapes. A coach, a division and a practice
series satisfy none of them, so the whole preview is refused before it is staged. The refusal is
honest — nothing is written — but the records are ordinary season edits the plan says the
destination accepts, so the correct outcome is a review, not a refusal.

## Behaviour after this change

For each of the four edits, a reviewed transfer against an existing hosted league:

1. shows the edit in the preview with its fields, its previous hosted editor and time, and either
   applies it on confirmation or reports an honest conflict when the destination disagrees;
2. writes it through the ordinary writer for that record kind, so the organization's own history
   and audit trail record it the way a web edit does;
3. keeps the record's persisted identity and its relationships — the practice series keeps its
   assignment ID, team, division and weekly slot; the coach keeps its ID, email and children; the
   division keeps its ID, name, eligibility band and schedule rules;
4. carries the matching local history entry (`changeSchedule.movePractice`, `applyPeople`,
   `saveDivisionRosterLimits`) so the offline actor, time and before/after values survive the
   transfer, exactly as `setPlayerStatus` already does for a player;
5. refuses by name, before the organization changes, any part of those records the deployment
   cannot represent.

Named refusals (the review keeps the destination's value and says why):

- a practice series whose team, division, weekly slot or season changed — those belong to a
  schedule operation, not a series edit;
- a date change to a series that is locked at the destination and is not being unlocked by the
  same reviewed edit;
- a series whose dates fall outside its weekly slot's availability window, or whose first date is
  after its last;
- a coach change other than the full name — email, status, certifications and children belong to
  the coach import and the roster operations;
- a division change other than its roster limits, or limits that are not
  `minRosterSize <= targetTeamSize <= maxRosterSize`;
- any of the three for a record whose season is already completed;
- an `applyPeople` history entry that mixes coach corrections with player ratings, or that does
  not name its original coach and season.

## Design

The slice follows `20261207070000_sync_player_changes.sql`, which is the shape the one passing
record kind already uses: a pure `*_sync_patch(prior, proposal)` that translates the portable
diff into exactly the patch the ordinary editor accepts (or `NULL` when it touches anything
unsupported), a `desktop_apply_*_sync` that authorizes, resolves the host row through its
lineage and calls the ordinary writer, a preview branch that names why a record is kept, and an
apply branch that dispatches to the wrapper.

Two ordinary writers did not exist and are added, rather than writing the rows inside the sync
function:

- `admin_update_coach(p_coach_id, p_changes)` — the coach editor the hosted app has never had.
  Only `full_name`; org-admin only; audited as `coach.updated`. A coach's status keeps its own
  writer (`admin_update_coach_status`) and its lifecycle rules.
- `admin_update_practice_series(p_assignment_id, p_changes)` — a narrow, audited edit of one
  saved series' dates and lock, modelled on `admin_cancel_practice_assignment`. It never moves
  the series to another slot or team; `persist_practice_schedule` and
  `enact_practice_recommendation` remain the only writers that re-plan a schedule.
  `capture_practice_versions` already records the before/after practice version for any write to
  `practice_assignments`, so the normal practice history needs no new code.

A division's roster limits go through the existing `admin_upsert_division_settings`, which audits
`settings.updated`. Because that RPC writes every team-generation column from its parameters, the
wrapper reads the current row first and passes the stored values for everything except the three
roster-limit columns, so unrelated metadata is preserved.

Decisions:

1. **Coach attribution conflicts are honest conflicts, not merged.** A coach's portable content
   carries `data.modifiedBy` and `data.modifiedAt`. The player slice special-cased those two
   top-level keys so that a concurrent hosted edit of a different field does not look like a
   competing change. For a coach they are nested under `data`, and the only field this slice
   can transfer is the name, so a concurrent hosted coach edit is a genuine competing edit; it
   surfaces as a conflict the reviewer resolves. No equivalent special case is added.
2. **A hosted-origin practice reads as locked.** `desktop_practice_locks` has no row for a
   practice the hosted planner created, and the snapshot reports `locked: true` for it. The lock
   patch therefore upserts, and an unlock of such a series is an ordinary reviewed edit.
3. **Only the edits named above.** A practice series that becomes TIME TBD, a coach email or
   status change, a division rename or age-band change, and an `applyPeople` batch carrying
   player ratings all stay refused. They are separate operations with their own review paths.

## Risks

- The preview and apply functions are replaced by guarded text substitution, the idiom these
  migrations use. The guard on the md5 of each old body makes a drifted deployment fail the
  migration instead of silently installing a different function.
- A new writer on `practice_assignments` could disturb the practice calendar. It changes only
  `effective_date_range`, never the slot, team, field or weekday, and refuses a range outside the
  slot's availability.
- Published games and locked rosters are untouched: this slice adds no branch that writes
  `game_assignments`, `teams` or `team_players`.

## Tasks and their tests

Every item has a control that fails without its fix, in
`supabase/tests/desktop_sync_season_edits.sql`. The file adopts a synthetic league with a venue,
field, weekly practice slot and two practice series, then exercises each edit through
`desktop_preview_organization_changes` and `desktop_apply_organization_changes`.

| Task | Test |
| --- | --- |
| Admit the three record kinds and their history into a review | each of the four edits previews as an update with no blocked reason, and the two controls still preview as updates |
| Write a practice series' end date and lock through the ordinary writer | the hosted `practice_assignments` row keeps its ID, team, slot, field and weekday; `effective_date_range` ends on the reviewed date; `desktop_practice_locks` holds the reviewed lock |
| Record the normal practice history | `league_record_versions` gains a `practice` version naming the confirming administrator with the previous and current `effective_date_range` |
| Write a coach's name through the ordinary writer | `coaches.full_name` changes, the email, status, certifications and children do not, and `audit_log` records `coach.updated` |
| Preserve the original offline editor on a coach | the next download reports the offline `modifiedBy` and `modifiedAt` |
| Write a division's roster limits through the ordinary writer | the three columns change, `team_count_override`, `min_teams`, `max_teams`, `plays_games`, name and age band do not |
| Carry the three local history entries | each becomes a `desktop_imported_history` row and reappears byte-identical in the next download |
| Refuse by name, before any write | a locked series' date change, a slot change, an out-of-window range, a coach email change, a non-limit division change and a mixed `applyPeople` batch each produce a blocked reason and leave the destination unchanged |
| Keep the reviewed revision check | an intervening hosted edit after preview refuses confirmation with `40001` and the intervening value survives |

## Not in this change

Flagged rather than widened (owner, November 29, 2026):

- A **first whole-league adoption** still refuses a `changeSchedule.movePractice` history entry,
  because no kind predicate claims it on the adoption path. A league that edited a practice
  offline before its first transfer therefore cannot be adopted. Pre-existing, and outside the
  four edits, which are edits to an organization that already holds the league.
- A practice series that becomes TIME TBD, a coach email or status correction, a division rename
  or age-band change, and an `applyPeople` batch that carries player ratings.
