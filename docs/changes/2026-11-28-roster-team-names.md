# Preserve a team name during a roster save

The administrator can rename a team while a roster review is open in another session. An ordinary
roster save carries the name it displayed when preparing the team rows. Preserve the current
database name on an existing team UUID in that case. New teams still take the proposed name.
Keep the explicit Rename action and the existing applied name override for a specific team.

The optional boolean `preserve_existing_name` travels on individual rows of the existing
`persist_team_schedule` request. Current web and core callers resolve applied overrides using
the row UUID or the snapshot's generator-ID mapping before sending JSON. The database chooses
the existing or submitted name inside its team upsert. The roster, coaching assignments and
audit remain in the same transaction. An unmarked legacy caller retains the historical
replacement behavior. During a mixed deployment, both the new caller and the migration are
required for protection. A historical override whose generator mapping is absent or was lost
in JSON keeps the legacy write behavior for that request. A current mapping that cannot bind
an applied name causes the save to be refused. Each applied rename needs a team and a
nonblank name. The submitted name is trimmed. Omitting the overrides list uses the snapshot’s
list, and passing an empty list requests an ordinary roster save.

Verify both save orders, the exact team UUIDs, a new team, an explicit override, an unmarked
legacy write and a malformed marker. Repeat the migration, smoke and revert on an isolated
database. The checked previous body includes the UTC function setting and the audited roster
writer. [PostgreSQL's conflict update semantics](https://www.postgresql.org/docs/17/sql-insert.html#SQL-ON-CONFLICT)
