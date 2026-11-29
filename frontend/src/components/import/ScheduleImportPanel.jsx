import React, {
  Suspense,
  lazy,
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
} from 'react';
import Papa from 'papaparse';
import {
  describeScheduleImportReason,
  describeScheduleImportSkip,
  parseScheduleRows,
  prepareGameImportFile,
  proposeScheduleMapping,
  resolveScheduleRows,
  scheduleImportConfirmCounts,
  SCHEDULE_IMPORT_LIMITS,
} from '@squadlogic/core/scheduleImport/index.js';
import { supabase } from '../../lib/supabaseClient.js';
import { logger } from '../../lib/logger.js';
import { withTimeout } from '../../lib/withTimeout.js';
import { useOrganization } from '../../contexts/OrganizationContext.jsx';
import Button from '../ui/Button.jsx';
import { NAMED, NamedList, Notice } from './importParts.jsx';
import { csvBlob, saveFile } from '../../utils/scheduleDownloads.js';
import { importFileSizeProblem } from '../../utils/importFileLimits.js';
import { sanitizeImportText } from '../../utils/importRows.js';
import { practiceImportConfirmCounts } from '@squadlogic/core/practiceImport/previewCounts.js';
import {
  confirmGameImport,
  discardGameImport,
  GAME_IMPORT_DISCARDABLE_STATUS,
  previewGameImport,
  readGameImportJobState,
  readGameImportLeague,
  readLatestGameImportJob,
  readSavedScheduleCsv,
  readStagedGameRows,
  readUnfinishedGameImportJobs,
  rollbackGameImport,
  saveGameImportMapping,
  startGameImport,
} from '../../utils/gameImportClient.js';
import {
  MAPPING_GROUPS,
  UNDECIDED,
  choiceOptions,
  decisionsFromChoices,
  entryProblem,
  mappingForJob,
  recordsInScope,
  shownChoice,
} from '../../utils/gameImportMapping.js';

// G5: recording an import as the publication baseline reads the whole saved schedule and makes the master export, so
// it is its own chunk, loaded before a requested recording or when looking up a rolled-back import. A chunk that cannot be loaded (a new
// deploy, a dropped connection) is said through the same callback as any other failure, never left to throw in render.
// React.lazy keeps what its loader settled to for good, so a failed load is not kept: the next recording or look-up
// (`baselinePart(...)()` at its start) makes a new lazy component, which loads the chunk again.
const loadBaseline = () => import('./ImportBaseline.jsx');
/** A component that reports `outcome` once, through the prop `report` names. */
const reportOnce = (report, outcome) =>
  function ChunkFailed(props) {
    const callback = props[report];
    useEffect(() => callback(outcome), [callback]);
    return null;
  };
/**
 * @param {string} name - the export of `ImportBaseline.jsx`
 * @param {(error: any) => (props: any) => null} onFailure - what stands in for it when the chunk does not load
 * @returns {() => React.LazyExoticComponent<React.ComponentType<any>>} the lazy component to use for a new recording or look-up
 */
function baselinePart(name, onFailure) {
  const make = () =>
    lazy(() =>
      loadBaseline().then(
        (m) => ({ default: m[name] }),
        (error) => {
          logger.error('The baseline module could not be loaded:', error);
          current = make();
          return { default: onFailure(error) };
        }
      )
    );
  let current = make();
  return () => current;
}
const nextRecorder = baselinePart('ImportBaselineRecorder', (error) =>
  reportOnce('onDone', {
    status: 'failed',
    message: `The import is applied, but no publication baseline was recorded: this page could not load what records it (${String(error?.message ?? error)}). "Record the baseline again" tries once more.`,
  })
);
const nextLookup = baselinePart('ImportBaselineLookup', (error) =>
  reportOnce('onResult', { status: 'unchecked', message: String(error?.message ?? error) })
);

/** The import's answer and a requested baseline can be interrupted by an app exit between writes. */
function LastImportBaseline({ jobId }) {
  const [attempt, setAttempt] = useState(0);
  const [result, setResult] = useState(
    /** @type {{ status: string, version?: number, message?: string } | null} */ (null)
  );
  // eslint-disable-next-line react-hooks/exhaustive-deps -- retry a failed chunk when the admin asks again
  const Lookup = useMemo(() => nextLookup(), [attempt]);
  const checking = attempt > 0 && result === null;
  useEffect(() => {
    if (!checking) return undefined;
    const timer = setTimeout(() => {
      setResult({ status: 'unchecked', message: 'The check received no answer within a minute.' });
    }, 60000);
    return () => clearTimeout(timer);
  }, [checking]);
  return (
    <div className="mt-2">
      <Button
        variant="secondary"
        size="sm"
        disabled={checking}
        onClick={() => {
          setResult(null);
          setAttempt((previous) => previous + 1);
        }}
      >
        Check publication baseline
      </Button>
      {checking && (
        <Suspense fallback={null}>
          <Lookup jobId={jobId} onResult={setResult} />
        </Suspense>
      )}
      <div role="status" className="text-sm text-text-secondary mt-1">
        {checking && 'Checking this import’s publication baseline…'}
        {result?.status === 'found' &&
          `This import recorded published baseline v${result.version}.`}
        {result?.status === 'unchecked' && `The baseline could not be checked. ${result.message}`}
        {result?.status === 'none' && (
          <>
            <p>No publication baseline was recorded for this import. Its games have been saved.</p>
            <p>
              To record the schedule as it stands now, review the files and publication options
              before choosing Upload to Storage.
            </p>
            <a href="/exports" className="linklike">
              Review the current schedule in Exports
            </a>
          </>
        )}
      </div>
    </div>
  );
}

// PR 11: the Practices tab's steps (mapping with its proposals and division settings, the preview with its flags and
// probable moves, the result) are their own chunk, loaded only when that tab is opened. A chunk that cannot be loaded
// is said where the steps would be, never left to throw in render; a reload loads it again.
const PracticeImportSteps = lazy(() =>
  import('./PracticeImportSteps.jsx').catch((error) => {
    logger.error('The practice import steps could not be loaded:', error);
    return {
      default: function StepsFailed() {
        return (
          <Notice tone="error" testId="practice-import-load-failed">
            {`This page could not load the practice import (${String(error?.message ?? error)}). Reload the page and try again.`}
          </Notice>
        );
      },
    };
  })
);

/**
 * The schedule import: upload, mapping, preview, confirm, result, roll back (plan
 * `docs/changes/2026-11-03-schedule-expansion.md` 4.2; PR 6, tasks F2, F7, F8).
 *
 * **One panel, a `kind` per file.** `KINDS` holds what differs between kinds (the words, the file's reader, the calls);
 * the steps, the mapping table and the confirm are the panel's. PR 11 adds the practice schedule as a second entry,
 * not a second panel.
 *
 * **What the admin sees is what the database staged and planned.** The mapping screen reads the rows the Edge function
 * staged (never the browser's own reading of the file); every count on the confirm screen is one function of the dry
 * run's result (`scheduleImportConfirmCounts`), and the same counts are what the confirm sends, so the apply is refused
 * when another admin's change made them untrue (`game_import_preview_stale`).
 *
 * **Nothing is created because nobody decided.** A label with no match opens undecided and its rows are listed as not
 * imported; a record is created only by a choice the admin made, and only after the confirm step listed it and the
 * admin ticked that list.
 */

/**
 * A call of the practice import's client, loaded when the Practices tab first calls it: the client and the practice
 * mapping it reads are not part of what the Games tab loads.
 *
 * @param {string} name  an export of `practiceImportClient.js`
 * @returns {(...args: any[]) => Promise<any>}
 */
const practiceCall =
  (name) =>
  (...args) =>
    import('../../utils/practiceImportClient.js').then((client) => client[name](...args));

/** @type {Readonly<Record<'games' | 'practices', any>>} */
const KINDS = Object.freeze({
  games: {
    noun: 'games',
    title: 'Import a game schedule',
    intro:
      'Bring in a schedule that already exists. Conflicts in the file are imported and flagged, never refused; a game with no time is kept on its date as TIME TBD.',
    columns:
      'Date, Start Time, End Time (or Length in minutes), Venue, Field, Division, Home Team, Away Team. Optional: Game ID, Week. Any other column is dropped and never stored.',
    // The browser's early reading is of what the client SENDS: the columns the import reads, found by name, so a wide
    // file is read whole and never refused for its width (the parse refuses more headers than a request takes).
    parseFile: (/** @type {any} */ input) => {
      const sent = prepareGameImportFile({
        headers: input.headers,
        rows: input.rows,
        clean: sanitizeImportText,
      });
      if (sent.refusal) return { ok: false, refusal: sent.refusal };
      return parseScheduleRows({ headers: sent.headers, rows: sent.rows, season: input.season });
    },
    start: startGameImport,
    readStaged: readStagedGameRows,
    readLeague: readGameImportLeague,
    propose: proposeScheduleMapping,
    resolve: resolveScheduleRows,
    saveMapping: saveGameImportMapping,
    preview: previewGameImport,
    confirm: confirmGameImport,
    rollback: rollbackGameImport,
    discard: discardGameImport,
    jobState: readGameImportJobState,
    latest: readLatestGameImportJob,
    unfinished: readUnfinishedGameImportJobs,
    exportSaved: readSavedScheduleCsv,
    exportFileName: 'squadlogic-game-schedule.csv',
    confirmCounts: scheduleImportConfirmCounts,
    readPrevious: null,
    /** The steps after the upload: null is the panel's own (the games mapping, preview and result below). */
    Steps: null,
    /** Whether the upload step asks the confirm step's two dates (decision 25). */
    takesDates: false,
    /** Whether an applied import may be recorded as the publication baseline (G5). */
    recordsBaseline: true,
    /** @param {any} season */
    uploadNote: (season) =>
      `Times are read on the season's clock${
        season?.timezone ? ` (${season.timezone})` : ''
      }. One file holds at most ${SCHEDULE_IMPORT_LIMITS.MAX_ROWS.toLocaleString('en-US')} rows. The import goes into ${
        season?.name || 'the active season'
      }.`,
    /** @param {any} job */
    describeLast: (job) =>
      `${job.fileName || 'A file'}: ${Number(job.result?.games?.inserted ?? 0)} games added, ${Number(
        job.result?.games?.updated ?? 0
      )} changed, ${Number(job.result?.time_tbd?.inserted ?? 0)} TIME TBD games added.`,
    lastNote:
      'It can be rolled back while no game it wrote has been changed, cancelled or had changes allowed since.',
    /** @param {any} undone */
    describeRolledBack: (undone) =>
      `The import was rolled back: ${Number(undone?.games?.deleted ?? 0)} games removed, ${Number(
        undone?.games?.restored ?? 0
      )} put back as they were.`,
  },
  // PR 11: the practice schedule (plan 4.11). Its file has no clock (a weekday and wall times), its preview is the
  // database's dry run, and its confirm refuses a stale preview in both import flows.
  practices: {
    noun: 'practices',
    title: 'Import a practice schedule',
    intro:
      'Bring in a practice schedule that already exists. Conflicts in the file are imported and flagged, never refused; nothing saved is changed or deleted, and the imported practices are saved, locked, as every saved practice is.',
    columns:
      'Team, Division, Day, Start, End (or Length in minutes), Location (or Venue), Field. Optional: Subunit (or Half, Side), Valid From, Valid Until, Capacity, Use ("hold" for a cell held for a non-team activity). A row with no Team is an open slot. Any other column is dropped and never stored.',
    // The practice parser is loaded when a practice file is read, not with the panel the Games tab loads.
    // The early reading is of what the client SENDS (`preparePracticeImportFile`: the columns the import reads, found
    // and keyed by their cleaned name), so a wide file is read whole and never refused for its width, and the browser
    // reads `<b>Day</b>` as the stage does. Its refusals (two headers of one column, more read headers than a request
    // takes) are the client's own words.
    parseFile: (/** @type {any} */ input) =>
      Promise.all([
        import('@squadlogic/core/practiceImport/parseRows.js'),
        import('@squadlogic/core/practiceImport/staging.js'),
      ]).then(([m, staging]) => {
        const sent = staging.preparePracticeImportFile({
          headers: input.headers,
          rows: input.rows,
          clean: sanitizeImportText,
        });
        if (sent.refusal) return { ok: false, refusal: sent.refusal };
        return m.parsePracticeRows({
          headers: sent.headers,
          rows: sent.rows,
          season: { startDate: input.season?.startDate, endDate: input.season?.endDate },
          dates: input.dates,
        });
      }),
    start: practiceCall('startPracticeImport'),
    readStaged: practiceCall('readStagedPracticeRows'),
    readLeague: practiceCall('readPracticeImportLeague'),
    saveMapping: practiceCall('savePracticeImportMapping'),
    preview: practiceCall('previewPracticeImport'),
    confirm: practiceCall('confirmPracticeImport'),
    rollback: practiceCall('rollbackPracticeImport'),
    discard: practiceCall('discardPracticeImport'),
    jobState: practiceCall('readPracticeImportJobState'),
    latest: practiceCall('readLatestPracticeImportJob'),
    unfinished: practiceCall('readUnfinishedPracticeImportJobs'),
    exportSaved: null,
    exportFileName: null,
    confirmCounts: practiceImportConfirmCounts,
    readPrevious: practiceCall('readPreviousPracticeMapping'),
    Steps: PracticeImportSteps,
    takesDates: true,
    recordsBaseline: false,
    /** @param {any} season */
    uploadNote: (season) =>
      `A practice is a weekday and two wall times, with no time zone. One file holds at most ${SCHEDULE_IMPORT_LIMITS.MAX_ROWS.toLocaleString('en-US')} rows. The import goes into ${
        season?.name || 'the active season'
      }.`,
    /** @param {any} job */
    describeLast: (job) =>
      `${job.fileName || 'A file'}: ${Number(job.result?.counts?.inserted ?? 0)} practices added, ${Number(
        job.result?.counts?.slots_created ?? 0
      )} practice slots created.`,
    lastNote:
      'It can be rolled back while no practice it added has been changed or has an exception since, and while the season is not completed.',
    /** @param {any} undone */
    describeRolledBack: (undone) => {
      const deleted = undone?.deleted ?? {};
      const kept = (undone?.kept ?? []).length;
      return `The import was rolled back: ${Number(undone?.assignments_deleted ?? 0)} practices removed${
        Number(undone?.assignments_already_gone ?? 0) > 0
          ? ` (${Number(undone.assignments_already_gone)} were gone already)`
          : ''
      }, ${Number(deleted.practice_slots ?? 0)} practice slots, ${Number(deleted.teams ?? 0)} teams, ${Number(
        deleted.divisions ?? 0
      )} divisions, ${Number(deleted.locations ?? 0)} locations, ${Number(deleted.fields ?? 0)} fields and ${Number(
        deleted.field_subunits ?? 0
      )} halves or sides it created removed.${
        kept > 0 ? ` ${kept} records it created are still in use and were kept.` : ''
      } Division practice settings saved with the import are not undone by a roll back.`;
    },
  },
});

/** A job the apply finished: its result is stored on it, and it can be rolled back. */
const APPLIED_STATUSES = new Set(['completed', 'completed_with_warnings']);
const DISCARDABLE_STATUS = GAME_IMPORT_DISCARDABLE_STATUS;

/** The counts of a preview, in the order and the words the confirm screen shows them. */
const COUNT_ROWS = Object.freeze([
  ['rows.staged', 'Rows in the file'],
  ['rows.games', 'Rows that are placed games'],
  ['rows.time_tbd', 'Rows that are TIME TBD games'],
  ['rows.refused', 'Rows not imported (listed below)'],
  ['rows.skipped', 'Rows skipped by your choice'],
  ['games.inserted', 'Games added'],
  ['games.updated', 'Games changed'],
  ['games.unchanged', 'Games already as the file has them'],
  ['time_tbd.inserted', 'TIME TBD games added'],
  ['time_tbd.updated', 'TIME TBD games changed'],
  ['time_tbd.unchanged', 'TIME TBD games already as the file has them'],
  ['time_tbd.removed', 'TIME TBD games the file now places'],
  ['time_tbd.converted', 'Placed games the file makes TIME TBD'],
  ['created.slots', 'Game slots created'],
  ['not_in_file', 'Games in the schedule that this file does not name (kept as they are)'],
]);
const CREATED_ROWS = Object.freeze([
  ['created.divisions', 'divisions', 'Divisions'],
  ['created.venues', 'venues', 'Venues'],
  ['created.fields', 'fields', 'Fields'],
  ['created.teams', 'teamShells', 'Teams (no players or coach yet)'],
  ['created.outside_teams', 'outsideTeams', 'Outside clubs'],
]);

/** A warning or reason code in words; a code this build has no words for is shown as it is, never hidden. */
function words(code) {
  try {
    return describeScheduleImportReason(code);
  } catch (error) {
    if (!(error instanceof Error)) throw error;
    return code;
  }
}

/**
 * A warning of the preview or the result as one line: where it is (a row of the file, a field, a team, by name) and
 * what it is, in words. The database names a field and a team by id; the league read for the mapping names them.
 *
 * @param {{ type: string, message?: string, details?: Record<string, any> }} warning
 * @param {{ fields: Array<{ id: string, name: string }>, teams: Array<{ id: string, name: string }> } | null} league
 */
function warningLine(warning, league) {
  const d = warning.details ?? {};
  const row = /^row-(\d+)$/.exec(String(d.rowKey ?? ''));
  const named = (list, id) => (list ?? []).find((item) => String(item.id) === String(id))?.name;
  const where = row
    ? `Row ${row[1]}`
    : d.fieldId
      ? `Field ${named(league?.fields, d.fieldId) ?? 'created by this import'}`
      : d.teamId
        ? `Team ${named(league?.teams, d.teamId) ?? 'created by this import'}`
        : null;
  return `${where ? `${where}: ` : ''}${words(warning.type)}`;
}

/**
 * @param {Object} props
 * @param {'games' | 'practices'} [props.kind]
 * @param {boolean} [props.isDemo] - a demo league reads no file: the parent's notice opens instead
 * @param {() => void} [props.onDemoBlocked]
 * @param {() => void} [props.onDone] - "Continue" after an applied import
 * @param {() => void} [props.onDownloadTemplate]
 * @param {any} [props.supabaseClient] - injected for tests
 */
export default function ScheduleImportPanel(props) {
  const { currentOrganization, currentSeasonSetting } = useOrganization();
  // One import belongs to ONE organization and season. The page stays mounted when the header switches either, so the
  // whole workflow is keyed by them: a switch discards the staged file, the preview, the pending confirm, the result
  // and its roll back, and an answer still in flight for the old scope lands in a component that is gone.
  const scopeKey = `${props.kind ?? 'games'}:${currentOrganization?.id ?? ''}:${currentSeasonSetting?.id ?? ''}`;
  return <ScheduleImportWorkflow key={scopeKey} {...props} />;
}

/** @param {Parameters<typeof ScheduleImportPanel>[0]} props */
function ScheduleImportWorkflow({
  kind = 'games',
  isDemo = false,
  onDemoBlocked,
  onDone,
  onDownloadTemplate,
  supabaseClient,
}) {
  const K = KINDS[kind];
  const client = supabaseClient ?? supabase;
  const { currentOrganization, currentSeasonSetting } = useOrganization();
  const organizationId = currentOrganization?.id ?? null;
  const seasonSettingsId = currentSeasonSetting?.id ?? null;
  const headingId = useId();
  const fileInputId = useId();
  const publishedId = useId();
  const createAckId = useId();
  const recordBaselineId = useId();
  const stepHeadingRef = useRef(/** @type {HTMLHeadingElement | null} */ (null));

  const [step, setStep] = useState(
    /** @type {'upload' | 'mapping' | 'preview' | 'result'} */ ('upload')
  );
  const [busy, setBusy] = useState(/** @type {string | null} */ (null));
  const [error, setError] = useState(/** @type {string | null} */ (null));
  const [fileName, setFileName] = useState('');
  const [jobId, setJobId] = useState(/** @type {string | null} */ (null));
  const [staging, setStaging] = useState(/** @type {any} */ (null));
  const [rows, setRows] = useState(/** @type {any[]} */ ([]));
  const [league, setLeague] = useState(/** @type {any} */ (null));
  const [choices, setChoices] = useState(
    /** @type {Record<string, Record<string, string>>} */ ({})
  );
  // The mapping AS IT IS STORED on the job, with what it would create: set only when the save succeeded. The
  // "Games arrive Published" box and the confirm's list of names read THIS, never what is being edited.
  const [sent, setSent] = useState(
    /** @type {{ published: boolean, creations: Record<string, Array<{ name: string }>>, mapping?: any, settings?: any[] } | null} */ (
      null
    )
  );
  const arrivePublished = sent?.published ?? true;
  const [preview, setPreview] = useState(/** @type {any} */ (null));
  const [stale, setStale] = useState(/** @type {any} */ (null));
  const [createAck, setCreateAck] = useState(false);
  // True while a confirm was sent and it is not known whether it was applied (its answer was lost and the job could
  // not be read): nothing is sent again and nothing is discarded until the job has been read.
  const [unknown, setUnknown] = useState(false);
  const [result, setResult] = useState(/** @type {any} */ (null));
  // What a roll back undid, and of WHICH job: the result screen of another import is not that import's.
  const [rolledBack, setRolledBack] = useState(
    /** @type {{ jobId: string, undone: any } | null} */ (null)
  );
  // G5: record the schedule the import leaves as the publication baseline. Its default is the STORED mapping's
  // "Games arrive Published", set again each time a mapping is stored; the admin can change it.
  const [recordBaseline, setRecordBaseline] = useState(false);
  // Once the admin has set the box, a later stored mapping leaves it as they set it.
  const [recordChosen, setRecordChosen] = useState(false);
  // What became of that recording, and for WHICH job (the next import's result is its own).
  const [baseline, setBaseline] = useState(
    /** @type {{ jobId: string, attempt: number, status: 'recording' | 'recorded' | 'failed' | 'unknown', message?: string } | null} */ (
      null
    )
  );
  // After a roll back: the baseline its import recorded, if any, which still describes the imported schedule.
  const [rolledBaseline, setRolledBaseline] = useState(
    /** @type {{ jobId: string, found: any } | null} */ (null)
  );
  const [lastImport, setLastImport] = useState(/** @type {any} */ (null));
  // PR 11, the Practices tab: the confirm step's two dates (decision 25), sent with the file; the alias file (read in
  // the browser, never uploaded); the previous import's mapping (a proposal); the division settings and the probable
  // moves the admin ticked; and what became of the ticked settings after the apply.
  const [practice, setPractice] = useState(
    /** @type {{ dates: { validFrom: string, validUntil: string }, aliasFile: { name: string, headers: string[], rows: any[] } | null, previous: any, settingsTicks: Record<string, boolean>, moveTicks: string[] }} */ ({
      dates: { validFrom: '', validUntil: '' },
      aliasFile: null,
      previous: null,
      settingsTicks: {},
      moveTicks: [],
    })
  );
  const [settingsOutcome, setSettingsOutcome] = useState(/** @type {any} */ (null));
  const [unfinished, setUnfinished] = useState(
    /** @type {Array<{ id: string, fileName: string, createdAt: string | null }>} */ ([])
  );

  // The step's heading takes focus when the step changes, so a keyboard or screen-reader user lands on what is new.
  const firstRender = useRef(true);
  useEffect(() => {
    if (firstRender.current) {
      firstRender.current = false;
      return;
    }
    stepHeadingRef.current?.focus();
  }, [step]);

  // The season's last applied import, so it can still be rolled back after a reload. `lastKey` asks for it again
  // (after an apply or a roll back).
  const [lastKey, setLastKey] = useState(0);
  const refreshLast = useCallback(() => setLastKey((n) => n + 1), []);
  useEffect(() => {
    if (!organizationId || !seasonSettingsId) return undefined;
    let current = true;
    K.latest(client, { organizationId, seasonSettingsId }).then(
      (job) => {
        if (current) setLastImport(job);
      },
      (err) => {
        // Said, not swallowed: the upload still works without it.
        logger.warn('The last schedule import could not be read:', err);
        if (current) setLastImport(null);
      }
    );
    // Imports that were checked and never confirmed (a closed tab): named on the upload step, with a way to end them.
    K.unfinished(client, { organizationId, seasonSettingsId }).then(
      (found) => {
        if (current) setUnfinished(found);
      },
      (err) => {
        logger.warn('The unfinished schedule imports could not be read:', err);
        if (current) setUnfinished([]);
      }
    );
    return () => {
      current = false;
    };
  }, [K, client, organizationId, seasonSettingsId, lastKey]);

  const decisions = useMemo(() => decisionsFromChoices(choices), [choices]);
  // The games mapping's own reading (the Practices tab's is its steps' own: `PracticeImportSteps.jsx`).
  const proposal = useMemo(
    () => (league && K.propose ? K.propose({ rows, league, decisions }) : null),
    [K, rows, league, decisions]
  );
  // What the rows resolve to under the mapping AS IT IS STORED (the admin's choices, and a match they left standing),
  // read the way the database reads it: a label with no stored decision is unknown, never matched for them.
  const resolved = useMemo(
    () =>
      league && proposal
        ? K.resolve({
            rows,
            league,
            decisions: mappingForJob(proposal, choices, true),
            explicitOnly: true,
          })
        : null,
    [K, rows, league, proposal, choices]
  );
  const undecided = useMemo(() => {
    if (!proposal) return 0;
    return MAPPING_GROUPS.reduce(
      (n, { group }) =>
        n +
        proposal[group].filter((e) => shownChoice(e, choices[group]?.[e.key]) === UNDECIDED).length,
      0
    );
  }, [proposal, choices]);

  const reset = useCallback(() => {
    setStep('upload');
    setBusy(null);
    setError(null);
    setFileName('');
    setJobId(null);
    setStaging(null);
    setRows([]);
    setLeague(null);
    setChoices({});
    setSent(null);
    setPreview(null);
    setStale(null);
    setCreateAck(false);
    setUnknown(false);
    setResult(null);
    setRolledBack(null);
    setRecordBaseline(false);
    setRecordChosen(false);
    setBaseline(null);
    setRolledBaseline(null);
    setPractice((prev) => ({
      dates: prev.dates,
      aliasFile: null,
      previous: null,
      settingsTicks: {},
      moveTicks: [],
    }));
    setSettingsOutcome(null);
  }, []);

  // False once this workflow is gone (the scope changed, or the page closed): a step that was waiting does not go on
  // to start the next one for a scope nobody is looking at.
  const alive = useRef(true);
  // The staged job this workflow would leave behind if it went away now: set while a job waits for its confirm,
  // cleared once it is applied or discarded, and while a confirm is in flight or its outcome is not known. Naming a
  // job here is not enough to discard it: `K.discard` reads the job and ends it only if it is still waiting.
  const pendingJob = useRef(/** @type {string | null} */ (null));
  useEffect(() => {
    pendingJob.current = jobId !== null && result === null ? jobId : null;
  }, [jobId, result]);
  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
      // Leaving the flow (another import tile, a switch of organization or season, the page closing in the app)
      // ends the staged job: a job nobody will confirm must not wait for its confirm forever. Best effort: a tab
      // that is simply closed never runs this, and the upload step names what it left (`unfinished`).
      const left = pendingJob.current;
      if (left !== null) {
        pendingJob.current = null;
        K.discard(client, left).catch((err) => {
          logger.warn('The staged import could not be discarded on leaving:', err);
        });
      }
    };
  }, [K, client]);

  const fail = (err, fallback) => {
    logger.error(fallback, err);
    setError(err?.message || fallback);
    setBusy(null);
  };

  // The confirm step's two dates (decision 25): sent with the file, where they stand in for a row's blank Valid From or
  // Valid Until ahead of the season's. The games file takes none.
  const confirmDates = K.takesDates
    ? {
        validFrom: practice.dates.validFrom || null,
        validUntil: practice.dates.validUntil || null,
      }
    : null;

  const handleFile = (file) => {
    if (!file) return;
    if (isDemo) {
      onDemoBlocked?.();
      return;
    }
    setError(null);
    if (file.type !== 'text/csv' && !file.name.toLowerCase().endsWith('.csv')) {
      setError('Please upload a CSV file.');
      return;
    }
    const tooLarge = importFileSizeProblem(file);
    if (tooLarge) {
      setError(tooLarge);
      return;
    }
    if (!organizationId || !seasonSettingsId) {
      setError('Choose an organization and a season first.');
      return;
    }
    setFileName(file.name);
    // A new file is a new import: what an earlier roll back said is not about this one.
    setRolledBack(null);
    setExportNote(null);
    setBusy('Reading the file');
    Papa.parse(file, {
      header: true,
      skipEmptyLines: true,
      error: (err) => fail(err, 'The file could not be read as CSV.'),
      complete: async ({ data, meta }) => {
        try {
          // Restore the original names so both imports classify exact repeats and aliases in one place.
          const renamed = meta.renamedHeaders ?? {};
          const headers = (meta.fields ?? []).map((name) =>
            Object.hasOwn(renamed, name) ? renamed[name] : name
          );
          // The browser's own reading is only the early answer for a file that cannot be imported at all (nothing is
          // created for it). What is imported is what the server reads and stages.
          const local = await K.parseFile({
            headers,
            rows: data,
            season: {
              timeZone: currentSeasonSetting?.timezone ?? null,
              startDate: currentSeasonSetting?.season_start ?? null,
              endDate: currentSeasonSetting?.season_end ?? null,
            },
            dates: confirmDates,
          });
          if (!local.ok) {
            setError(local.refusal?.message ?? 'The file cannot be imported.');
            setBusy(null);
            return;
          }
          if (data.length === 0) {
            setError(`The file has a header row and no ${K.noun}.`);
            setBusy(null);
            return;
          }
          if (!alive.current) return;
          setBusy('Checking the file');
          const started = await K.start(client, {
            organizationId,
            seasonSettingsId,
            fileName: file.name,
            headers,
            rows: data,
            dates: confirmDates,
          });
          const [stagedRows, leagueView, previous] = await Promise.all([
            K.readStaged(client, started.jobId),
            K.readLeague(client, { organizationId, seasonSettingsId }),
            K.readPrevious
              ? K.readPrevious(client, { organizationId, seasonSettingsId }).catch((err) => {
                  // Said, not swallowed: the mapping step works without the previous import's proposals.
                  logger.warn('The previous practice import could not be read:', err);
                  return null;
                })
              : null,
          ]);
          if (K.readPrevious) setPractice((prev) => ({ ...prev, previous }));
          setJobId(started.jobId);
          setStaging(started.summary);
          setRows(stagedRows);
          setLeague(leagueView);
          setChoices({});
          setBusy(null);
          setStep('mapping');
        } catch (err) {
          fail(err, 'The file could not be checked.');
        }
      },
    });
  };

  const runPreview = async (published) => {
    if (!jobId || !proposal || !league) return;
    // The mapping that is sent, and what IT would create: taken once, here, so a choice changed while the call is in
    // flight is in neither the stored mapping nor the list the confirm shows.
    const mapping = mappingForJob(proposal, choices, published);
    const creations = K.resolve({ rows, league, decisions: mapping, explicitOnly: true }).creations;
    await previewWith(mapping, creations, published);
  };

  /**
   * Store a mapping on the job and make its preview (the database's dry run). Both kinds come here: the games mapping
   * from `runPreview`, the Practices tab's from its steps, each with the names of what that mapping would create.
   *
   * @param {Record<string, any>} mapping
   * @param {Record<string, Array<{ name: string }>>} creations
   * @param {boolean} published
   * @param {any[]} [settings]  the Practices tab's ticked division settings, saved after the apply
   */
  const previewWith = async (mapping, creations, published, settings = []) => {
    if (!jobId) return;
    setError(null);
    setStale(null);
    setCreateAck(false);
    setBusy('Working out what the import would do');
    try {
      await K.saveMapping(client, jobId, mapping);
    } catch (err) {
      // Nothing was stored: the mapping on the job, the box and any preview on screen are as they were.
      fail(err, 'The choices could not be saved.');
      return;
    }
    if (!alive.current) return;
    // From here the job holds THIS mapping. A preview of the one before it is no longer the import's.
    setSent({ published: published === true, creations, mapping, settings });
    // The baseline's default follows the mapping now stored, ticked when its games arrive Published (decision 15),
    // until the admin sets the box themselves.
    if (!recordChosen) setRecordBaseline(published === true);
    setPreview(null);
    try {
      const made = await K.preview(client, jobId);
      if (!alive.current) return;
      setPreview(made);
      setBusy(null);
      setStep('preview');
    } catch (err) {
      // The choices are saved and there is no preview of them: back to the names, where "Preview the import" makes one.
      setStep('mapping');
      fail(err, 'The preview could not be made.');
    }
  };

  const counts = useMemo(() => (preview ? K.confirmCounts(preview) : null), [K, preview]);
  const createdTotal = counts
    ? CREATED_ROWS.reduce((n, [key]) => n + Number(counts[key] ?? 0), 0)
    : 0;

  // An import that is applied: its result screen, and (G5) its baseline when the admin asked for one. The recording
  // reads the schedule after the apply; the import is never undone for a recording that fails.
  const showApplied = (applied) => {
    setResult(applied);
    setBusy(null);
    setStep('result');
    refreshLast();
    if (K.recordsBaseline && recordBaseline && jobId && baseline?.jobId !== jobId) {
      setBaseline({ jobId, attempt: 1, status: 'recording' });
      setBusy('Recording the publication baseline');
    }
  };
  // A recording that failed, or whose outcome is not known, can be made again: it asks for the import's baseline
  // first and writes only if there is none (the snapshot id is unique, so a second write is refused anyway).
  const recordAgain = () => {
    if (!baseline || baseline.jobId !== jobId) return;
    setBaseline({ jobId, attempt: baseline.attempt + 1, status: 'recording' });
    setBusy('Recording the publication baseline');
  };
  const onBaselineDone = useCallback((outcome) => {
    setBaseline((prev) => (prev ? { ...prev, ...outcome } : prev));
    setBusy(null);
  }, []);
  const onBaselineFound = useCallback((found) => {
    setRolledBaseline((prev) => (prev ? { ...prev, found } : prev));
  }, []);

  // What became of a confirm, read from the job itself. The apply's answer can be lost after the database committed
  // it (a dropped connection, a gateway timeout), so a failed confirm says nothing about the schedule: the job does.
  const settleConfirm = async (cause) => {
    if (!jobId || !alive.current) return;
    let state;
    try {
      state = await K.jobState(client, jobId);
    } catch (err) {
      logger.error('The import could not be read after its confirm failed:', cause, err);
      if (!alive.current) return;
      // Nothing is known. The job is not offered for a second confirm and is not discarded (`pendingJob` stays
      // empty): "Check again" reads it once more.
      setUnknown(true);
      setBusy(null);
      return;
    }
    if (!alive.current) return;
    setUnknown(false);
    if (APPLIED_STATUSES.has(String(state.status)) && state.result) {
      // It was applied: the same screen as if the answer had arrived, with its roll back.
      if (cause) logger.warn('The import was applied and its answer was lost:', cause);
      setError(null);
      showApplied(state.result);
      return;
    }
    if (state.status === DISCARDABLE_STATUS) {
      // Read as still waiting: nothing was written, so it can be confirmed again, or discarded.
      pendingJob.current = jobId;
      const why = cause?.message ? ` ${cause.message}` : '';
      logger.error('The import was not applied:', cause);
      setError(`The import was not applied: nothing was saved.${why}`);
      setBusy(null);
      return;
    }
    // Neither applied with a result this page can show nor waiting (ended or rolled back from somewhere else): not
    // this workflow's to confirm or discard any more. The upload step lists what the season holds.
    logger.error('The import is no longer waiting for its confirm:', state.status, cause);
    reset();
    setError(
      `This import is no longer waiting to be confirmed (its status is "${String(state.status ?? 'not found')}"), so nothing was sent again. The last import and any unfinished one are listed below.`
    );
    refreshLast();
  };

  const handleConfirm = async () => {
    if (!jobId || !counts || !organizationId || unknown) return;
    setError(null);
    // Confirm belongs to the club and job shown at the click, including while the baseline code loads.
    // Leaving the page must not discard a job the admin has already confirmed.
    pendingJob.current = null;
    if (K.recordsBaseline && recordBaseline) {
      setBusy('Loading the publication baseline tool');
      try {
        await withTimeout(loadBaseline(), 30_000, 'Publication baseline tool');
      } catch (error) {
        logger.error('The publication baseline tool could not load before import:', error);
        if (!alive.current) {
          // No apply was sent. Use the same guarded cleanup as leaving an unconfirmed preview.
          await K.discard(client, jobId).catch((err) => {
            logger.warn('The staged import could not be discarded on leaving:', err);
          });
          return;
        }
        pendingJob.current = jobId;
        setError(
          'No games were imported. The publication baseline tool could not load. Your preview and choices are still here. Try Confirm and import again, or uncheck Record this schedule to continue without a baseline. If this page needs an update, reload and choose the file again.'
        );
        setBusy(null);
        return;
      }
    }
    setBusy('Importing');
    try {
      const outcome = await K.confirm(client, {
        organizationId,
        seasonSettingsId,
        jobId,
        confirmed: counts,
        // the Practices tab's ticked division settings, saved after the apply (the games confirm takes none)
        extra: { settings: sent?.settings ?? [] },
      });
      if (outcome.status === 'stale') {
        pendingJob.current = jobId;
        // Nothing was written. The new preview replaces the old one, and what changed is said.
        setStale(outcome);
        setPreview(outcome.preview);
        setCreateAck(false);
        setBusy(null);
        return;
      }
      setSettingsOutcome(outcome.settings ?? null);
      showApplied(outcome.result);
    } catch (err) {
      // No answer, or a refusal: either way the job says what happened, and it is read before anything else.
      await settleConfirm(err);
    }
  };

  const handleCheckAgain = async () => {
    setError(null);
    setBusy('Checking the import');
    await settleConfirm(null);
  };

  const handleRollback = async (id) => {
    setError(null);
    setBusy('Rolling the import back');
    try {
      const undone = await K.rollback(client, { jobId: id, organizationId, seasonSettingsId });
      setRolledBack({ jobId: id, undone });
      // The baseline the import recorded (if it did) is never changed or removed: it is found and said, below.
      setRolledBaseline({ jobId: id, found: null });
      setBusy(null);
      refreshLast();
    } catch (err) {
      fail(err, 'The import could not be rolled back.');
    }
  };

  // G3: the saved schedule as a file this import reads (a file exported here imports here, with no change).
  const [exportNote, setExportNote] = useState(/** @type {string | null} */ (null));
  const handleExport = async () => {
    if (!organizationId || !seasonSettingsId) return;
    setError(null);
    setExportNote(null);
    setBusy('Reading the saved schedule');
    try {
      const saved = await K.exportSaved(client, {
        organizationId,
        seasonSettingsId,
        timeZone: currentSeasonSetting?.timezone ?? null,
      });
      setBusy(null);
      if (saved.rows.length === 0) {
        setExportNote('There is no saved game to download yet.');
        return;
      }
      saveFile(K.exportFileName, csvBlob(saved.csv));
      const left = saved.omitted.noPlace + saved.omitted.unknownRecord;
      setExportNote(
        `Downloaded ${saved.rows.length} games.${
          left > 0
            ? ` ${left} saved games could not be written (no readable time, field or team) and are not in the file.`
            : ''
        }${
          saved.omitted.repeatedHour > 0
            ? ` ${saved.omitted.repeatedHour} saved games start in the hour the clocks repeat when they go back, the second time round; the file cannot tell that from the first, so they are not in the file.`
            : ''
        }${
          saved.omitted.undatedTbd > 0
            ? ` ${saved.omitted.undatedTbd} TIME TBD games have no date and are not in the file (the file needs a date).`
            : ''
        }`
      );
    } catch (err) {
      fail(err, 'The saved schedule could not be read.');
    }
  };

  /** Explain the saved status when the job can no longer be discarded. */
  const notDiscarded = (status) =>
    APPLIED_STATUSES.has(String(status))
      ? 'That import was applied in the meantime, so it was not discarded. It is listed as the last import, where it can be rolled back.'
      : 'That import was no longer waiting to be confirmed, so there was nothing to discard.';

  const handleDiscard = async () => {
    // With the outcome of a confirm unknown, the job is not this button's to end ("Check again" first).
    if (unknown) return;
    let said = null;
    if (jobId) {
      pendingJob.current = null;
      try {
        const ended = await K.discard(client, jobId);
        if (!ended.discarded) said = notDiscarded(ended.status);
      } catch (err) {
        // A staged import wrote nothing. Its job stays `ready_to_apply` (nothing expires it): the upload step lists
        // it as unfinished, where it can be discarded again. The reason is logged.
        logger.warn('The staged import could not be discarded:', err);
      }
    }
    reset();
    if (said) setError(said);
    refreshLast();
  };

  const handleDiscardUnfinished = async (id) => {
    setError(null);
    setBusy('Discarding the unfinished import');
    try {
      const ended = await K.discard(client, id);
      if (!ended.discarded) setError(notDiscarded(ended.status));
      setBusy(null);
      refreshLast();
    } catch (err) {
      fail(err, 'The unfinished import could not be discarded.');
    }
  };

  const setChoice = (group, key, value) =>
    setChoices((prev) => ({ ...prev, [group]: { ...(prev[group] ?? {}), [key]: value } }));
  const setAllUndecided = (group, value) => {
    if (!proposal) return;
    setChoices((prev) => {
      const next = { ...(prev[group] ?? {}) };
      for (const entry of proposal[group]) {
        if (shownChoice(entry, prev[group]?.[entry.key]) === UNDECIDED) next[entry.key] = value;
      }
      return { ...prev, [group]: next };
    });
  };

  // This import's own roll back (the result screen), as against the roll back of an earlier one (the upload screen).
  const rolledBackHere = rolledBack !== null && rolledBack.jobId === jobId;
  const undone = rolledBack?.undone ?? null;
  // Why an import that would write nothing would write nothing, from the counts (the flag alone does not say).
  const nothingWhy = (() => {
    if (!counts || counts.nothing_to_apply !== true) return null;
    const refused = Number(counts['rows.refused'] ?? 0);
    const skipped = Number(counts['rows.skipped'] ?? 0);
    const held = Object.entries(counts)
      .filter(([key]) => key.startsWith('games.skipped.'))
      .reduce((n, [, value]) => n + Number(value), 0);
    if (refused === 0 && skipped === 0 && held === 0) {
      return 'Nothing to apply: the schedule already holds every game of this file as the file has it.';
    }
    const parts = [];
    if (refused > 0) parts.push(`${refused} ${refused === 1 ? 'row is' : 'rows are'} not imported`);
    if (skipped > 0)
      parts.push(`${skipped} ${skipped === 1 ? 'row is' : 'rows are'} skipped by your choice`);
    if (held > 0) {
      parts.push(
        `${held} ${held === 1 ? 'game is' : 'games are'} Published and the file would change ${held === 1 ? 'it' : 'them'}`
      );
    }
    return `Nothing will be written: ${parts.join(', ')}; every other game of the file is already as the file has it. Go back to the names to decide the ones that are not imported, or allow changes to a Published game first.`;
  })();

  // The lazy part for THIS recording or look-up, fixed while it runs; a new one is taken for the next (a failed chunk
  // load is not kept, `baselinePart`).
  const recordingKey =
    baseline?.status === 'recording' ? `${baseline.jobId}:${baseline.attempt}` : null;
  // eslint-disable-next-line react-hooks/exhaustive-deps -- a new lazy part per recording, by its key
  const ImportBaselineRecorder = useMemo(() => nextRecorder(), [recordingKey]);
  const lookupKey = rolledBaseline && rolledBaseline.found === null ? rolledBaseline.jobId : null;
  // eslint-disable-next-line react-hooks/exhaustive-deps -- a new lazy part per look-up, by its key
  const ImportBaselineLookup = useMemo(() => nextLookup(), [lookupKey]);

  // After a roll back, the baseline its import recorded, said: it still describes the games the roll back removed.
  const found = rolledBaseline?.found ?? null;
  const rolledBaselineNote = rolledBaseline && (
    <>
      {found === null && (
        <Suspense fallback={null}>
          <ImportBaselineLookup
            key={rolledBaseline.jobId}
            jobId={rolledBaseline.jobId}
            onResult={onBaselineFound}
          />
        </Suspense>
      )}
      {found?.status === 'found' && (
        <Notice tone="warning" testId="schedule-import-baseline-rolled-back">
          {`Published baseline v${found.version}, recorded from this import, still describes the imported schedule: a baseline is never changed or removed. Compared with it, "Changes since publication" lists what this roll back removed or put back; choose another baseline there to compare with the schedule as it is now.`}
        </Notice>
      )}
      {found?.status === 'unchecked' && (
        <Notice tone="warning" testId="schedule-import-baseline-rolled-back">
          {`Whether a publication baseline was recorded from this import could not be checked (${found.message}). If one was, it still describes the imported schedule, not the schedule as it is now.`}
        </Notice>
      )}
    </>
  );

  const stepTitle = {
    upload: `1 of 4: choose the file`,
    mapping: '2 of 4: say what each name in the file is',
    preview: '3 of 4: review and confirm',
    result: rolledBackHere ? '4 of 4: the import was rolled back' : '4 of 4: the import is applied',
  }[step];

  return (
    <section
      data-testid="schedule-import-panel"
      data-kind={kind}
      aria-labelledby={headingId}
      className="bg-bg-surface border border-border-subtle rounded-lg p-4 sm:p-6 max-w-full min-w-0 text-left"
    >
      <h3 id={headingId} className="text-lg font-semibold text-text-primary">
        {K.title}
      </h3>
      <p className="text-sm text-text-secondary max-w-prose mt-1">{K.intro}</p>
      <h4
        ref={stepHeadingRef}
        tabIndex={-1}
        data-testid="schedule-import-step"
        className="text-sm font-semibold text-text-primary mt-4 mb-3 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-blue-400/80 rounded-sm"
      >
        {`Step ${stepTitle}`}
      </h4>

      <div aria-live="polite" className="space-y-2 mb-3">
        {busy && <Notice testId="schedule-import-busy">{`${busy}...`}</Notice>}
        {error && (
          <Notice tone="error" testId="schedule-import-error">
            {error}
          </Notice>
        )}
        {unknown && (
          <Notice tone="error" testId="schedule-import-unknown">
            <p>
              It is not known whether the import was applied: its answer did not arrive, and the
              import could not be read. Nothing is sent again and nothing is discarded until it has
              been read.
            </p>
            <div className="mt-2">
              <Button
                variant="secondary"
                size="sm"
                disabled={busy !== null}
                onClick={handleCheckAgain}
              >
                Check again
              </Button>
            </div>
          </Notice>
        )}
      </div>

      {step === 'upload' && (
        <div>
          <p className="text-sm text-text-secondary max-w-prose">
            <span className="font-semibold text-text-primary">Columns: </span>
            {K.columns}
          </p>
          <p className="text-sm text-text-secondary max-w-prose mt-2">
            {K.uploadNote(currentSeasonSetting)}
          </p>
          {K.takesDates && (
            <fieldset className="mt-4 max-w-prose" data-testid="practice-import-dates">
              <legend className="text-sm font-semibold text-text-primary">
                Dates for rows that leave them blank (optional)
              </legend>
              <p className="text-xs text-text-muted mt-1">
                {`A row's own Valid From and Valid Until come first, then these, then the season's (${
                  currentSeasonSetting?.season_start ?? 'none'
                } to ${currentSeasonSetting?.season_end ?? 'none'}). They are read when the file is checked: choose them before the file.`}
              </p>
              <div className="flex flex-wrap gap-4 mt-2">
                {[
                  ['validFrom', 'First date, for a blank Valid From'],
                  ['validUntil', 'Last date, for a blank Valid Until'],
                ].map(([key, label]) => (
                  <label key={key} className="flex flex-col text-sm text-text-secondary gap-1">
                    {label}
                    <input
                      type="date"
                      className="rounded-md border border-border-subtle bg-bg-surface text-text-primary px-2 py-1 text-sm focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-blue-400/80"
                      value={practice.dates[key]}
                      min={currentSeasonSetting?.season_start ?? undefined}
                      max={currentSeasonSetting?.season_end ?? undefined}
                      disabled={busy !== null}
                      onChange={(event) => {
                        const value = event.target.value;
                        setPractice((prev) => ({
                          ...prev,
                          dates: { ...prev.dates, [key]: value },
                        }));
                      }}
                    />
                  </label>
                ))}
              </div>
            </fieldset>
          )}
          <div className="flex flex-wrap items-center gap-3 mt-4">
            <label
              htmlFor={fileInputId}
              className="btn btn-primary cursor-pointer focus-within:outline-none focus-within:ring-2 focus-within:ring-blue-400/80 focus-within:ring-offset-2 focus-within:ring-offset-bg-surface"
            >
              Choose a CSV file
              <input
                id={fileInputId}
                data-testid="schedule-import-file"
                type="file"
                accept=".csv"
                className="sr-only"
                disabled={busy !== null}
                onClick={(event) => {
                  if (isDemo) {
                    event.preventDefault();
                    onDemoBlocked?.();
                  }
                }}
                onChange={(event) => {
                  handleFile(event.target.files?.[0]);
                  event.target.value = '';
                }}
              />
            </label>
            {onDownloadTemplate && (
              <Button variant="secondary" onClick={onDownloadTemplate}>
                Download the template
              </Button>
            )}
            {K.exportSaved && (
              <Button variant="ghost" disabled={busy !== null} onClick={handleExport}>
                Download the saved schedule as CSV
              </Button>
            )}
          </div>
          {exportNote && (
            <div className="mt-3">
              <Notice testId="schedule-import-export-note">{exportNote}</Notice>
            </div>
          )}

          {unfinished.length > 0 && (
            <section
              data-testid="schedule-import-unfinished"
              aria-label="Unfinished imports"
              className="mt-6 border-t border-border-subtle pt-4"
            >
              <h4 className="text-sm font-semibold text-text-primary">
                {`Unfinished imports (${unfinished.length})`}
              </h4>
              <p className="text-xs text-text-muted mt-1 max-w-prose">
                Each of these files was checked and never confirmed. Nothing of it was written.
                Discard it, then choose the file again if you still want it.
              </p>
              <ul className="mt-2 space-y-2">
                {unfinished.map((job) => (
                  <li
                    key={job.id}
                    className="flex flex-wrap items-center gap-3 text-sm text-text-secondary"
                  >
                    <span className="break-words">
                      {`${job.fileName || 'A file'}${job.createdAt ? `, started ${job.createdAt.slice(0, 10)}` : ''}`}
                    </span>
                    <Button
                      variant="secondary"
                      size="sm"
                      disabled={busy !== null}
                      onClick={() => handleDiscardUnfinished(job.id)}
                    >
                      Discard it
                    </Button>
                  </li>
                ))}
              </ul>
            </section>
          )}

          {lastImport && !rolledBack && (
            <section
              data-testid="schedule-import-last"
              aria-label="The last import"
              className="mt-6 border-t border-border-subtle pt-4"
            >
              <h4 className="text-sm font-semibold text-text-primary">The last import</h4>
              <p className="text-sm text-text-secondary mt-1 break-words">
                {K.describeLast(lastImport)}
              </p>
              <p className="text-xs text-text-muted mt-1 max-w-prose">{K.lastNote}</p>
              {K.recordsBaseline && (
                <LastImportBaseline key={lastImport.id} jobId={lastImport.id} />
              )}
              <div className="mt-2">
                <Button
                  variant="danger"
                  size="sm"
                  disabled={busy !== null}
                  onClick={() => handleRollback(lastImport.id)}
                >
                  Roll back the last import
                </Button>
              </div>
            </section>
          )}
          {rolledBack && (
            <div className="mt-4">
              <Notice tone="success" testId="schedule-import-rolled-back">
                {K.describeRolledBack(undone)}
              </Notice>
              {K.recordsBaseline && <div className="mt-2">{rolledBaselineNote}</div>}
            </div>
          )}
        </div>
      )}

      {K.Steps && step !== 'upload' && staging && league && (
        <Suspense
          fallback={
            <p role="status" className="text-sm text-text-secondary">
              Loading the practice import...
            </p>
          }
        >
          <K.Steps
            step={step}
            fileName={fileName}
            staging={staging}
            rows={rows}
            league={league}
            choices={choices}
            setChoices={setChoices}
            practice={practice}
            setPractice={setPractice}
            sent={sent}
            preview={preview}
            stale={stale}
            counts={counts}
            createAck={createAck}
            setCreateAck={setCreateAck}
            result={result}
            settingsOutcome={settingsOutcome}
            busy={busy}
            unknown={unknown}
            rolledBackHere={rolledBackHere}
            undone={undone}
            jobId={jobId}
            onPreview={(mapping, creations, settings) =>
              previewWith(mapping, creations, false, settings)
            }
            onConfirm={handleConfirm}
            onBack={() => setStep('mapping')}
            onCancel={handleDiscard}
            onRollback={handleRollback}
            onReset={reset}
            onDone={onDone}
            describeRolledBack={K.describeRolledBack}
          />
        </Suspense>
      )}

      {!K.Steps && step === 'mapping' && proposal && staging && (
        <div>
          <p
            className="text-sm text-text-secondary max-w-prose"
            data-testid="schedule-import-staged"
          >
            {`${fileName}: ${staging.rows} rows read. ${staging.ok} placed games, ${staging.tbd} with no time (TIME TBD), ${staging.refused} that cannot be imported.`}
            {staging.dropped_columns.length > 0 &&
              ` Columns not read and not stored: ${staging.dropped_columns.join(', ')}.`}
          </p>
          <NamedList
            testId="schedule-import-upload-warnings"
            heading="Rows the import kept and changed"
            total={staging.warnings.length}
            items={staging.warnings.map((w) => `Row ${w.row}: ${w.message}`)}
          />
          <NamedList
            testId="schedule-import-upload-refused"
            heading="Rows that cannot be imported"
            total={staging.refused_rows.length}
            items={staging.refused_rows.map((r) => `Row ${r.row}: ${r.message}`)}
          />
          <p className="text-sm text-text-secondary max-w-prose mt-4">
            A name that matches exactly one of your records is matched for you; change it if it is
            wrong. A name with no match is not imported until you say what it is. Nothing is created
            until you confirm the list on the next step.
          </p>

          {MAPPING_GROUPS.map(({ group, title, noun, kind: entryKind }) => {
            const entries = proposal[group];
            if (entries.length === 0) return null;
            const open = entries.filter(
              (e) => shownChoice(e, choices[group]?.[e.key]) === UNDECIDED
            ).length;
            return (
              <section key={group} data-testid={`schedule-import-map-${group}`} className="mt-5">
                <div className="flex flex-wrap items-center justify-between gap-2 mb-2">
                  <h5 className="text-sm font-semibold text-text-primary">
                    {`${title} (${entries.length}${open > 0 ? `, ${open} not decided` : ''})`}
                  </h5>
                  {open > 0 && (
                    <div className="flex flex-wrap gap-2">
                      <Button
                        variant="ghost"
                        size="sm"
                        disabled={busy !== null}
                        onClick={() => setAllUndecided(group, 'create')}
                      >
                        {`Create every undecided ${noun}`}
                      </Button>
                      {entryKind === 'team' && (
                        <Button
                          variant="ghost"
                          size="sm"
                          disabled={busy !== null}
                          onClick={() => setAllUndecided(group, 'outside')}
                        >
                          Mark every undecided team an outside club
                        </Button>
                      )}
                      <Button
                        variant="ghost"
                        size="sm"
                        disabled={busy !== null}
                        onClick={() => setAllUndecided(group, 'skip')}
                      >
                        {`Skip every undecided ${noun}`}
                      </Button>
                    </div>
                  )}
                </div>
                <div className="overflow-x-auto max-w-full">
                  <table className="w-full text-left text-sm text-text-secondary">
                    <thead className="text-xs uppercase text-text-muted border-b border-border-subtle">
                      <tr>
                        <th scope="col" className="px-2 py-2">
                          In the file
                        </th>
                        <th scope="col" className="px-2 py-2">
                          Rows
                        </th>
                        <th scope="col" className="px-2 py-2">
                          What it is
                        </th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-border-subtle">
                      {entries.map((entry) => {
                        const value = shownChoice(entry, choices[group]?.[entry.key]);
                        const records = recordsInScope(entry, league, proposal, choices);
                        const options = choiceOptions(entry, records);
                        const parent = entry.divisionLabel ?? entry.venueLabel ?? null;
                        const problem = value === UNDECIDED ? null : entryProblem(entry);
                        const name = parent ? `${entry.label} (${parent})` : entry.label;
                        return (
                          <tr key={entry.key} data-testid={`schedule-import-entry-${group}`}>
                            <th scope="row" className="px-2 py-2 font-medium text-text-primary">
                              {entry.label}
                              {parent && (
                                <span className="block text-xs font-normal text-text-muted">
                                  {`in ${parent}`}
                                </span>
                              )}
                            </th>
                            <td className="px-2 py-2 tabular-nums">{entry.rowCount}</td>
                            <td className="px-2 py-2">
                              <select
                                aria-label={`What ${name} is`}
                                disabled={busy !== null}
                                className="w-full max-w-md rounded-md border border-border-subtle bg-bg-surface text-text-primary px-2 py-1 text-sm focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-blue-400/80"
                                value={options.some((o) => o.value === value) ? value : UNDECIDED}
                                onChange={(event) =>
                                  setChoice(group, entry.key, event.target.value)
                                }
                              >
                                {options.map((option) => (
                                  <option key={option.value} value={option.value}>
                                    {option.label}
                                  </option>
                                ))}
                              </select>
                              {value === UNDECIDED && (
                                <span className="block text-xs text-status-warning-text mt-1">
                                  Not decided: its rows will not be imported.
                                </span>
                              )}
                              {problem && (
                                <span className="block text-xs text-status-error-text mt-1">
                                  {problem}
                                </span>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              </section>
            );
          })}

          {resolved && (
            <p
              data-testid="schedule-import-mapping-summary"
              className="text-sm text-text-secondary mt-4"
            >
              {`With these choices: ${resolved.counts.ok} placed games and ${resolved.counts.tbd} TIME TBD games would be imported, ${resolved.counts.refused} rows not imported, ${resolved.counts.skipped} skipped.${
                undecided > 0 ? ` ${undecided} names are not decided.` : ''
              }`}
            </p>
          )}
          <div className="flex flex-wrap gap-3 mt-4">
            <Button
              variant="primary"
              disabled={busy !== null}
              onClick={() => runPreview(arrivePublished)}
            >
              Preview the import
            </Button>
            <Button variant="secondary" disabled={busy !== null} onClick={handleDiscard}>
              Cancel this import
            </Button>
          </div>
        </div>
      )}

      {!K.Steps && step === 'preview' && preview && counts && (
        <div>
          {stale && (
            <div className="mb-4">
              <Notice tone="warning" testId="schedule-import-stale" role="alert">
                <p>{stale.message}</p>
                <ul className="list-disc pl-5 mt-1">
                  {stale.differing.slice(0, NAMED).map((key) => (
                    <li key={key}>
                      {`${COUNT_ROWS.find(([k]) => k === key)?.[1] ?? CREATED_ROWS.find(([k]) => k === key)?.[2] ?? key}: was ${String(
                        stale.confirmed?.[key] ?? 0
                      )}, now ${String(stale.current?.[key] ?? 0)}`}
                    </li>
                  ))}
                </ul>
              </Notice>
            </div>
          )}

          {nothingWhy ? (
            <Notice testId="schedule-import-nothing">{nothingWhy}</Notice>
          ) : (
            <p className="text-sm text-text-secondary max-w-prose">
              This is what the import will do. Nothing has been written yet.
            </p>
          )}

          <dl
            data-testid="schedule-import-counts"
            className="mt-3 rounded-lg border border-border-subtle divide-y divide-border-subtle max-w-xl"
          >
            {COUNT_ROWS.map(([key, label]) => (
              <div key={key} className="flex items-baseline justify-between gap-3 px-3 py-2">
                <dt className="text-sm text-text-secondary">{label}</dt>
                <dd
                  data-testid={`schedule-import-count-${key}`}
                  className="text-sm font-semibold text-text-primary tabular-nums"
                >
                  {Number(counts[key] ?? 0)}
                </dd>
              </div>
            ))}
          </dl>

          <section data-testid="schedule-import-creations" className="mt-4">
            <h4 className="text-sm font-semibold text-text-primary mb-1">
              {`What will be created (${createdTotal})`}
            </h4>
            {createdTotal === 0 ? (
              <p className="text-sm text-text-secondary">
                Nothing: every game uses records you already have.
              </p>
            ) : (
              <ul className="text-sm text-text-secondary space-y-2">
                {CREATED_ROWS.filter(([key]) => Number(counts[key] ?? 0) > 0).map(
                  ([key, listKey, label]) => {
                    // the names of the mapping that was SENT and is stored, not of what is being edited
                    const names = (sent?.creations?.[listKey] ?? []).map((c) => c.name);
                    return (
                      <li key={key} data-testid={`schedule-import-created-${listKey}`}>
                        <span className="font-semibold text-text-primary">{`${label}: ${Number(counts[key])}`}</span>
                        <span className="block break-words">
                          {names.slice(0, NAMED).join(', ')}
                          {names.length > NAMED ? `, and ${names.length - NAMED} more` : ''}
                        </span>
                      </li>
                    );
                  }
                )}
              </ul>
            )}
          </section>

          <NamedList
            testId="schedule-import-refused"
            heading="Rows that will not be imported"
            total={Number(counts['rows.refused'] ?? 0)}
            items={(preview.listed?.refused ?? []).map(
              (r) => `Row ${r.row_number}: ${r.message || words(r.reason)}`
            )}
          />
          <NamedList
            testId="schedule-import-skipped"
            heading="Rows skipped by your choice"
            total={Number(counts['rows.skipped'] ?? 0)}
            items={(preview.listed?.skipped ?? []).map(
              (r) => `Row ${r.row_number}: the ${r.kind} "${r.label}" is skipped`
            )}
          />
          <NamedList
            testId="schedule-import-skipped-games"
            heading="Games the import will not change"
            total={(preview.listed?.skipped_games ?? []).length}
            items={(preview.listed?.skipped_games ?? []).map(
              (g) => `Row ${g.row_number}: ${describeScheduleImportSkip(g.reason)}`
            )}
          />
          <NamedList
            testId="schedule-import-warnings"
            heading="Flagged, and imported anyway"
            total={(preview.warnings ?? []).length}
            items={(preview.warnings ?? []).map((w) => warningLine(w, league))}
          />

          <p
            data-testid="schedule-import-coverage"
            className="text-xs text-text-muted max-w-prose mt-4"
          >
            Checked: a field with two games at once, a team with two games at once. Not checked by
            the import: coach overlap, hosting balance, shared space, travel time between fields.
          </p>

          <div className="mt-4 space-y-3">
            <label
              htmlFor={publishedId}
              className="flex items-start gap-2 text-sm text-text-primary"
            >
              <input
                id={publishedId}
                type="checkbox"
                className="mt-1"
                checked={arrivePublished}
                disabled={busy !== null}
                // The box shows the STORED mapping. A change is asked of the database first; the box moves when the
                // save took, and stays when it did not.
                onChange={(event) => runPreview(event.target.checked)}
              />
              <span>
                Games arrive Published
                <span className="block text-xs text-text-muted">
                  A Published game is held where it is: regeneration and moves leave it alone until
                  you allow changes to it.
                </span>
              </span>
            </label>
            <label
              htmlFor={recordBaselineId}
              className="flex items-start gap-2 text-sm text-text-primary"
            >
              <input
                id={recordBaselineId}
                type="checkbox"
                className="mt-1"
                checked={recordBaseline}
                disabled={busy !== null}
                onChange={(event) => {
                  setRecordChosen(true);
                  setRecordBaseline(event.target.checked);
                }}
              />
              <span>
                Record this schedule as the baseline for Changes since publication
                <span className="block text-xs text-text-muted">
                  Once the import is applied, the schedule as it then stands is recorded: the rows
                  the Exports page records when it uploads its files. Changes since publication then
                  shows what changes from here. Ticked when the games arrive Published.
                </span>
              </span>
            </label>
            {createdTotal > 0 && (
              <label
                htmlFor={createAckId}
                className="flex items-start gap-2 text-sm text-text-primary"
              >
                <input
                  id={createAckId}
                  data-testid="schedule-import-create-ack"
                  type="checkbox"
                  className="mt-1"
                  checked={createAck}
                  onChange={(event) => setCreateAck(event.target.checked)}
                />
                <span>{`Create the ${createdTotal} records listed above`}</span>
              </label>
            )}
          </div>

          <div className="flex flex-wrap gap-3 mt-4">
            <Button
              variant="primary"
              disabled={
                busy !== null ||
                unknown ||
                counts.nothing_to_apply === true ||
                (createdTotal > 0 && !createAck)
              }
              onClick={handleConfirm}
            >
              Confirm and import
            </Button>
            <Button
              variant="secondary"
              disabled={busy !== null || unknown}
              onClick={() => setStep('mapping')}
            >
              Back to the names
            </Button>
            <Button variant="ghost" disabled={busy !== null || unknown} onClick={handleDiscard}>
              Cancel this import
            </Button>
          </div>
        </div>
      )}

      {!K.Steps && step === 'result' && result && (
        <div>
          {rolledBackHere ? (
            <Notice tone="success" testId="schedule-import-rolled-back">
              {`The import was rolled back: ${Number(undone?.games?.deleted ?? 0)} games removed, ${Number(
                undone?.games?.restored ?? 0
              )} put back as they were.${
                (undone?.kept ?? []).length > 0
                  ? ` ${(undone.kept ?? []).length} records it created are still in use and were kept.`
                  : ''
              }`}
            </Notice>
          ) : (
            <Notice tone="success" testId="schedule-import-applied">
              {`Imported: ${Number(result.games?.inserted ?? 0)} games added, ${Number(
                result.games?.updated ?? 0
              )} changed, ${Number(result.time_tbd?.inserted ?? 0)} TIME TBD games added.${
                result.arrive_published ? ' The new games are Published.' : ''
              }`}
            </Notice>
          )}
          {rolledBackHere && <div className="mt-2">{rolledBaselineNote}</div>}
          {baseline?.jobId === jobId && baseline.status === 'recording' && (
            <Suspense fallback={null}>
              <ImportBaselineRecorder
                key={recordingKey}
                jobId={baseline.jobId}
                fileName={fileName}
                checkFirst={baseline.attempt > 1}
                onDone={onBaselineDone}
              />
            </Suspense>
          )}
          {!rolledBackHere && baseline?.jobId === jobId && baseline.status !== 'recording' && (
            <div className="mt-2">
              <Notice
                tone={
                  baseline.status === 'recorded'
                    ? 'success'
                    : baseline.status === 'unknown'
                      ? 'warning'
                      : 'error'
                }
                role={baseline.status === 'unknown' ? 'alert' : undefined}
                testId="schedule-import-baseline"
              >
                <p>{baseline.message}</p>
                {baseline.status !== 'recorded' && (
                  <div className="mt-2">
                    <Button
                      variant="secondary"
                      size="sm"
                      disabled={busy !== null}
                      onClick={recordAgain}
                    >
                      Record the baseline again
                    </Button>
                  </div>
                )}
              </Notice>
            </div>
          )}
          <dl
            data-testid="schedule-import-result-counts"
            className="mt-3 rounded-lg border border-border-subtle divide-y divide-border-subtle max-w-xl"
          >
            {COUNT_ROWS.map(([key, label]) => (
              <div key={key} className="flex items-baseline justify-between gap-3 px-3 py-2">
                <dt className="text-sm text-text-secondary">{label}</dt>
                <dd className="text-sm font-semibold text-text-primary tabular-nums">
                  {Number(scheduleImportConfirmCounts(result)[key] ?? 0)}
                </dd>
              </div>
            ))}
          </dl>
          <NamedList
            testId="schedule-import-result-refused"
            heading="Rows that were not imported"
            total={Number(result.rows?.refused ?? 0)}
            items={(result.listed?.refused ?? []).map(
              (r) => `Row ${r.row_number}: ${r.message || words(r.reason)}`
            )}
          />
          <NamedList
            testId="schedule-import-result-warnings"
            heading="Flagged, and imported anyway"
            total={(result.warnings ?? []).length}
            items={(result.warnings ?? []).map((w) => warningLine(w, league))}
          />
          <div className="flex flex-wrap gap-3 mt-4">
            {!rolledBackHere && jobId && (
              <Button
                variant="danger"
                disabled={busy !== null}
                onClick={() => handleRollback(jobId)}
              >
                Roll back this import
              </Button>
            )}
            <Button variant="secondary" disabled={busy !== null} onClick={reset}>
              Import another file
            </Button>
            {onDone && !rolledBackHere && (
              <Button variant="primary" disabled={busy !== null} onClick={onDone}>
                Continue
              </Button>
            )}
          </div>
        </div>
      )}
    </section>
  );
}
