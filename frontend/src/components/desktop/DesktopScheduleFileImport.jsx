import FileDropArea from '../ui/FileDropArea.jsx';
import React, { useEffect, useMemo, useRef, useState } from 'react';
import Button from '../ui/Button.jsx';
import {
  flatScheduleRows,
  inspectPracticeGrid,
  openLocalScheduleFile,
  practiceGridRows,
  proposeScheduleColumns,
  scheduleColumnNames,
} from '../../lib/localScheduleWorkbook.js';
import {
  resolveLocalScheduleFile,
  selectedScheduleFilePlan,
} from '../../lib/localScheduleImportMapping.js';
import GridMap, { gridDefaults } from './DesktopScheduleGridMap.jsx';

const message = (error) => (error instanceof Error ? error.message : String(error));
const display = (value) => String(value ?? '').trim();
const readable = (code) => String(code).replace(/-/g, ' ');
function attempt(fn) {
  try {
    return { result: fn(), problem: '' };
  } catch (error) {
    return { result: null, problem: message(error) };
  }
}
function describeGame(row, snapshot, facilities) {
  const teams = [...snapshot.teams, ...(snapshot.externalTeams ?? [])];
  const name = (id) => teams.find((t) => t.id === id)?.name ?? 'Newly mapped team';
  const slot = facilities.gameSlots.find((s) => s.id === row.slotId);
  const field = slot && facilities.fields.find((f) => f.id === slot.field_id)?.name;
  const time = row.start
    ? new Intl.DateTimeFormat(undefined, {
        dateStyle: 'medium',
        timeStyle: 'short',
        timeZone: snapshot.league.timeZone,
      }).format(new Date(row.start))
    : (row.date ?? 'Date pending') + ' · TIME TBD';
  return (
    name(row.homeTeamId) +
    ' vs ' +
    name(row.awayTeamId) +
    ' · ' +
    time +
    (field ? ' · ' + field : '')
  );
}
function ImportWorkspace({ kind, snapshot, facilityClient, client, onSaved }) {
  const { id, seasonId, revision } = snapshot.league;
  const [facilities, setFacilities] = useState(null),
    [jobs, setJobs] = useState([]),
    [reload, setReload] = useState(0);
  const [book, setBook] = useState(null),
    [sheet, setSheet] = useState(''),
    [header, setHeader] = useState(0),
    [columns, setColumns] = useState({}),
    [mode, setMode] = useState('table');
  const [cells, setCells] = useState([]),
    [grid, setGrid] = useState(null);
  const [excluded, setExcluded] = useState(new Set()),
    [rowFilter, setRowFilter] = useState(''),
    [chooseRows, setChooseRows] = useState(false);
  const [gridValue, setGridValue] = useState(null),
    [choices, setChoices] = useState({}),
    [preview, setPreview] = useState(null),
    [confirmed, setConfirmed] = useState(false),
    [undo, setUndo] = useState(null);
  const [error, setError] = useState(''),
    [activity, setActivity] = useState(''),
    [busy, setBusy] = useState(false);
  const epoch = useRef(0),
    picker = useRef(null),
    applyId = useRef(''),
    undoId = useRef(''),
    heading = useRef(null);
  useEffect(() => {
    let current = true;
    const cancelPending = () => {
      epoch.current += 1;
    };
    setError('');
    setBusy(false);
    setFacilities(null);
    setPreview(null);
    setConfirmed(false);
    Promise.all([facilityClient.readFacilities(id, seasonId), client.readHistory(id, seasonId)])
      .then(([f, h]) => {
        if (current) {
          if (f.revision !== revision || h.revision !== revision)
            throw Error('The season changed. Reopen it before importing.');
          setFacilities(f);
          setJobs(h.jobs.filter((j) => j.kind === kind));
        }
      })
      .catch((e) => {
        if (current) setError(message(e));
      });
    return () => {
      current = false;
      cancelPending();
    };
  }, [id, seasonId, revision, kind, reload, facilityClient, client]);
  function clearPreview() {
    epoch.current++;
    setPreview(null);
    setConfirmed(false);
    setError('');
    setBusy(false);
    setActivity('');
  }
  function selectSheet(b, name) {
    clearPreview();
    setSheet('');
    setCells([]);
    setGrid(null);
    setHeader(0);
    setExcluded(new Set());
    setChooseRows(false);
    setRowFilter('');
    setGridValue(null);
    setChoices({});
    setMode('table');
    setColumns({});
    if (!name) return;
    try {
      const rows = b.selectCells(name),
        g = kind === 'practices' && inspectPracticeGrid(rows, b.selectedMerges(name));
      if (g && g.blocks.length) {
        setMode('grid');
        setGridValue(gridDefaults(g, snapshot, facilities));
      }
      setColumns(proposeScheduleColumns(kind, rows[0] ?? []));
      setCells(rows);
      setGrid(g || null);
      setSheet(name);
    } catch (e) {
      setError(message(e));
    }
  }
  async function openFile(file) {
    clearPreview();
    setBook(null);
    setSheet('');
    if (!file) return;
    const version = epoch.current;
    setBusy(true);
    try {
      const b = await openLocalScheduleFile(file);
      if (version !== epoch.current) return;
      setBook({ ...b, sourceLabel: file.name });
      if (b.sheets.length === 1) selectSheet(b, b.sheets[0].name);
    } catch (e) {
      if (version === epoch.current) setError(message(e));
    } finally {
      if (version === epoch.current) setBusy(false);
    }
  }
  const core = useMemo(() => {
    if (!sheet || !facilities) return { result: null, problem: '' };
    return attempt(() => {
      const table =
        mode === 'grid'
          ? practiceGridRows(grid, gridValue)
          : flatScheduleRows(kind, cells, header, columns);
      return {
        ...resolveLocalScheduleFile(kind, table, snapshot, facilities, choices),
        omitted: table.omitted ?? 0,
      };
    });
  }, [sheet, facilities, mode, grid, gridValue, kind, cells, header, columns, snapshot, choices]);
  async function run(operation) {
    const version = epoch.current;
    setBusy(true);
    setError('');
    try {
      const update = await operation();
      if (version === epoch.current) await update();
    } catch (e) {
      if (version === epoch.current) setError(message(e));
    } finally {
      if (version === epoch.current) setBusy(false);
    }
  }
  const plan = useMemo(
    () => (core.result ? selectedScheduleFilePlan(core.result.plan, excluded) : null),
    [core, excluded]
  );
  const rows = plan ? [...core.result.plan.games, ...core.result.plan.practices] : [];
  const kept = plan ? plan.games.length + plan.practices.length : 0;
  const review = () =>
    run(async () => {
      const p = await client.preview(id, seasonId, revision, plan);
      return () => {
        setPreview(p);
        applyId.current = crypto.randomUUID();
        setConfirmed(false);
        requestAnimationFrame(() => heading.current?.focus());
      };
    });
  const apply = () =>
    run(async () => {
      const result = await client.apply(
        id,
        seasonId,
        revision,
        plan,
        preview.previewToken,
        confirmed,
        applyId.current,
        book.sourceLabel
      );
      return async () => {
        setActivity('Saved import at revision ' + result.revision + '.');
        setPreview(null);
        setBook(null);
        setSheet('');
        if (picker.current) picker.current.value = '';
        setReload((n) => n + 1);
        await onSaved();
      };
    });
  const rollback = () =>
    run(async () => {
      const result = await client.rollback(id, seasonId, revision, undo, undoId.current);
      return async () => {
        setActivity('Undid import at revision ' + result.revision + '.');
        setUndo(null);
        setReload((n) => n + 1);
        await onSaved();
      };
    });
  const partial =
    core.result &&
    (kept < core.result.total || core.result.omitted > 0 || core.result.issues.length > 0);
  const rowLabel = (row) => core.result?.sourceLabels?.[row] ?? 'Row ' + row;
  const reviewNeeded = partial || preview?.updated > 0 || preview?.warnings.length > 0;
  const gridReady =
    mode !== 'grid' ||
    (grid &&
      gridValue &&
      grid.grounds.every(
        (g) =>
          gridValue.grounds[g]?.skip ||
          (gridValue.grounds[g]?.location?.trim() && gridValue.grounds[g]?.field?.trim())
      ) &&
      grid.teamLabels.every(
        (t) => gridValue.holds.includes(t) || gridValue.teamDivisions[t]?.trim()
      ) &&
      grid.blocks.every((b) =>
        b.entries.every((e) => !e.mergedArea || !e.team || gridValue.holds.includes(e.team))
      ));
  return (
    <section className="card" aria-label={kind + ' file import'}>
      <h3>Import {kind} from a file</h3>
      {error && (
        <div role="alert">
          {error}{' '}
          <Button
            variant="secondary"
            onClick={() => {
              setReload((n) => n + 1);
              if (core.result) setPreview(null);
            }}
          >
            Reload import data
          </Button>
        </div>
      )}
      {activity && <p role="status">{activity}</p>}
      <FileDropArea
        label="Schedule CSV or Excel workbook"
        help="Drop a schedule CSV or Excel workbook here. Review the fixtures before applying changes."
        accept=".csv,.xlsx"
        onFile={openFile}
        inputRef={picker}
        disabled={!facilities || busy}
      />
      {book && (
        <label>
          Worksheet
          <select value={sheet} onChange={(e) => selectSheet(book, e.target.value)}>
            <option value="">Choose a worksheet</option>
            {book.sheets.map((s) => (
              <option key={s.name} value={s.name}>
                {s.name}
              </option>
            ))}
          </select>
        </label>
      )}
      {sheet && (
        <>
          <fieldset disabled={busy}>
            <legend>Worksheet layout</legend>
            {grid?.blocks.length > 0 && (
              <label>
                Layout
                <select
                  value={mode}
                  onChange={(e) => {
                    clearPreview();
                    setChoices({});
                    setMode(e.target.value);
                  }}
                >
                  <option value="table">One row per fixture</option>
                  <option value="grid">Weekly practice grid</option>
                </select>
              </label>
            )}
            {mode === 'grid' ? (
              <GridMap
                grid={grid}
                value={gridValue}
                onChange={(v) => {
                  clearPreview();
                  setGridValue(v);
                  setChoices({});
                }}
                facilities={facilities}
                snapshot={snapshot}
              />
            ) : (
              <>
                <label>
                  Header row
                  <input
                    type="number"
                    min="1"
                    max={cells.length}
                    value={header + 1}
                    onChange={(e) => {
                      const n = Number(e.target.value) - 1;
                      if (n < 0 || n >= cells.length) return;
                      clearPreview();
                      setHeader(n);
                      setColumns(proposeScheduleColumns(kind, cells[n]));
                      setChoices({});
                    }}
                  />
                </label>
                <details>
                  <summary>Map worksheet columns</summary>
                  {scheduleColumnNames(kind).map((c) => (
                    <label key={c}>
                      {c} column
                      <select
                        value={columns[c] ?? -1}
                        onChange={(e) => {
                          clearPreview();
                          setChoices({});
                          setColumns({ ...columns, [c]: Number(e.target.value) });
                        }}
                      >
                        <option value="-1">Unused</option>
                        {cells[header]?.map((h, i) => (
                          <option key={i} value={i}>
                            {i + 1} · {display(h) || 'Unnamed column'}
                          </option>
                        ))}
                      </select>
                    </label>
                  ))}
                </details>
              </>
            )}
          </fieldset>
          {core.problem && <p role="status">{core.problem}</p>}
          {core.result && (
            <>
              <p>
                {core.result.accepted} of {core.result.total} rows ready.{' '}
                {core.result.omitted > 0 && core.result.omitted + ' grid cells omitted.'}
              </p>
              <label>
                <input
                  type="checkbox"
                  checked={chooseRows}
                  onChange={(e) => setChooseRows(e.target.checked)}
                />{' '}
                Choose individual rows to leave out
              </label>
              {chooseRows && (
                <section aria-label="Individual schedule rows">
                  <label>
                    Find worksheet row or cell
                    <input value={rowFilter} onChange={(e) => setRowFilter(e.target.value)} />
                  </label>
                  <p>
                    {rows.length - kept} explicitly excluded. The first 100 matching rows are shown.
                  </p>
                  {rows
                    .filter((row) => rowLabel(row.row).includes(rowFilter))
                    .slice(0, 100)
                    .map((row) => (
                      <label key={row.row}>
                        <input
                          type="checkbox"
                          checked={excluded.has(row.row)}
                          onChange={(e) => {
                            clearPreview();
                            const next = new Set(excluded);
                            if (e.target.checked) next.add(row.row);
                            else next.delete(row.row);
                            setExcluded(next);
                          }}
                        />
                        Leave out {rowLabel(row.row)}
                      </label>
                    ))}
                </section>
              )}
              {core.result.sections
                .filter((g) => g.entries.length)
                .map((g) => (
                  <details key={g.group}>
                    <summary>
                      {g.title} ({g.entries.length})
                    </summary>
                    {g.entries.some((entry) => entry.value === 'undecided') && (
                      <Button
                        variant="secondary"
                        disabled={busy}
                        onClick={() => {
                          const next = { ...choices[g.group] };
                          for (const entry of g.entries)
                            if (
                              entry.value === 'undecided' &&
                              entry.options.some((o) => o.value === 'create')
                            )
                              next[entry.key] = 'create';
                          clearPreview();
                          setChoices({ ...choices, [g.group]: next });
                        }}
                      >
                        Choose to create all undecided{' '}
                        {g.group === 'teams' ? 'club teams' : g.title.toLowerCase()}
                      </Button>
                    )}
                    {g.entries.map((entry) => (
                      <label key={entry.key}>
                        {entry.label}
                        {entry.divisionLabel
                          ? ' · ' + entry.divisionLabel
                          : entry.venueLabel
                            ? ' · ' + entry.venueLabel
                            : ''}
                        <select
                          disabled={busy}
                          value={entry.value}
                          onChange={(e) => {
                            clearPreview();
                            setChoices({
                              ...choices,
                              [g.group]: { ...choices[g.group], [entry.key]: e.target.value },
                            });
                          }}
                        >
                          {entry.options.map((o) => (
                            <option key={o.value} value={o.value}>
                              {o.label}
                            </option>
                          ))}
                        </select>
                      </label>
                    ))}
                  </details>
                ))}
              {core.result.issues.length > 0 && (
                <details>
                  <summary>Worksheet findings ({core.result.issues.length})</summary>
                  <ul>
                    {core.result.issues.map((r) => (
                      <li key={r.row}>
                        {rowLabel(r.row)} · {readable(r.status)} {r.reason}{' '}
                        {r.flags.map((f) => f.message ?? readable(f.code)).join(' ')}
                      </li>
                    ))}
                  </ul>
                </details>
              )}
              {!gridReady && (
                <p>
                  Choose a venue and field or explicitly skip every ground. Assign a division or
                  mark a non-team activity for each label. Mark merged activity blocks as non-team
                  activities.
                </p>
              )}
              <Button disabled={busy || !gridReady || !kept} onClick={review}>
                Preview saved changes
              </Button>
            </>
          )}
        </>
      )}
      {preview && (
        <section aria-label="Schedule file preview">
          <h4 ref={heading} tabIndex={-1}>
            Review changes to {snapshot.league.seasonName}
          </h4>
          <p>
            {preview.created} new fixtures · {preview.updated} updated · {preview.unchanged}{' '}
            unchanged · {preview.unplaced} TIME TBD · {preview.open} open slots · {preview.refused}{' '}
            refused rows
          </p>
          <p>
            {preview.entities} new league records and {preview.slots} new availability slots
          </p>
          {preview.changes.map((c) => (
            <p key={c.row}>
              {rowLabel(c.row)} · {describeGame(c.before, snapshot, facilities)} →{' '}
              {describeGame(c.after, snapshot, facilities)}
              {c.previousAt ? ' · Last edited ' + new Date(c.previousAt).toLocaleString() : ''}
            </p>
          ))}
          {preview.warnings.length > 0 && (
            <ul>
              {preview.warnings.map((w, i) => (
                <li key={i}>
                  {rowLabel(w.row)} · {readable(w.code)}
                </li>
              ))}
            </ul>
          )}
          {reviewNeeded && (
            <label>
              <input
                type="checkbox"
                checked={confirmed}
                onChange={(e) => setConfirmed(e.target.checked)}
              />
              I reviewed the changed, flagged and omitted rows and confirm this import.
            </label>
          )}
          <Button disabled={busy || (reviewNeeded && !confirmed)} onClick={apply}>
            Apply schedule file
          </Button>
        </section>
      )}
      {jobs.length > 0 && (
        <section aria-label="Schedule file history">
          <h4>Past {kind} imports</h4>
          <ul>
            {jobs.map((job) => (
              <li key={job.id}>
                Revision {job.appliedRevision} · {new Date(job.at).toLocaleString()} · {job.created}{' '}
                new · {job.updated} updated{' '}
                {job.status === 'applied' ? (
                  <Button
                    variant="secondary"
                    disabled={busy}
                    onClick={() => {
                      setUndo(job.id);
                      undoId.current = crypto.randomUUID();
                    }}
                  >
                    Undo import at revision {job.appliedRevision}
                  </Button>
                ) : (
                  'Undone'
                )}
              </li>
            ))}
          </ul>
          {undo && (
            <div>
              <p>
                Remove the changes made by this import? Later changes to an affected record need
                review.
              </p>
              <Button variant="danger" disabled={busy} onClick={rollback}>
                Confirm undo
              </Button>{' '}
              <Button variant="secondary" onClick={() => setUndo(null)}>
                Keep import
              </Button>
            </div>
          )}
        </section>
      )}
    </section>
  );
}
export default function DesktopScheduleFileImport(props) {
  return (
    <ImportWorkspace
      key={props.snapshot.league.id + '/' + props.snapshot.league.seasonId + '/' + props.kind}
      {...props}
    />
  );
}
