import { useEffect, useState } from 'react';
import Button from '../ui/Button.jsx';
import DesktopDivisionRename from './DesktopDivisionRename.jsx';
import DesktopDivisionScheduleRules from './DesktopDivisionScheduleRules.jsx';
import DesktopSeasonLifecycle, { DesktopSeasonRules } from './DesktopSeasonLifecycle.jsx';
import { useDesktopAction } from './useDesktopAction.js';

function DivisionBand({ division, league, client, onSaved }) {
  const [band, setBand] = useState(() => ({
    minAge: division.min_age ?? '',
    maxAge: division.max_age ?? '',
    birthdateStart: division.birthdate_start ?? '',
    birthdateEnd: division.birthdate_end ?? '',
    genderPolicy: division.gender_policy ?? '',
  }));
  const [operationId, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change(key, value) {
    setBand((previous) => ({ ...previous, [key]: value }));
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      const values = {
        ...band,
        minAge: band.minAge === '' ? null : Number(band.minAge),
        maxAge: band.maxAge === '' ? null : Number(band.maxAge),
        genderPolicy: band.genderPolicy || null,
        birthdateStart: band.birthdateStart || null,
        birthdateEnd: band.birthdateEnd || null,
      };
      if ((values.minAge === null) !== (values.maxAge === null) || values.minAge > values.maxAge)
        throw new Error('Enter both ages in order, or leave both blank.');
      if (
        Boolean(values.birthdateStart) !== Boolean(values.birthdateEnd) ||
        values.birthdateStart > values.birthdateEnd
      )
        throw new Error('Enter both birthdate limits in order, or leave both blank.');
      await client.saveDivisionAgeBand(
        league.id,
        league.seasonId,
        league.revision,
        division.id,
        values,
        operationId
      );
      onSaved('Eligibility saved for ' + division.name + '.');
    });
  }
  return (
    <details>
      <summary>{division.name}</summary>
      {client.renameDivision && (
        <DesktopDivisionRename
          division={division}
          league={league}
          client={client}
          onSaved={onSaved}
        />
      )}
      {division.importAliases?.length > 0 && (
        <p>Previous import names: {division.importAliases.join(', ')}</p>
      )}
      <form className="local-fields" onSubmit={save}>
        <fieldset disabled={action.busy} className="local-fields">
          <legend>Eligibility for {division.name}</legend>
          {[
            ['Minimum age', 'minAge'],
            ['Maximum age', 'maxAge'],
          ].map(([label, key]) => (
            <label key={key}>
              {label}
              <input
                type="number"
                min="1"
                max="25"
                value={band[key]}
                onChange={(e) => change(key, e.target.value)}
              />
            </label>
          ))}
          <label>
            Division policy
            <select
              value={band.genderPolicy}
              onChange={(e) => change('genderPolicy', e.target.value)}
            >
              <option value="">Unspecified</option>
              <option value="coed">Coed</option>
              <option value="boys">Boys</option>
              <option value="girls">Girls</option>
            </select>
          </label>
          {[
            ['Earliest eligible birthdate', 'birthdateStart'],
            ['Latest eligible birthdate', 'birthdateEnd'],
          ].map(([label, key]) => (
            <label key={key}>
              {label}
              <input type="date" value={band[key]} onChange={(e) => change(key, e.target.value)} />
            </label>
          ))}
          <Button type="submit" variant="secondary">
            Save eligibility
          </Button>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
    </details>
  );
}

function SeasonCalendar({ league, client, onSaved }) {
  const [settings, setSettings] = useState(() => ({
    timeZone: league.timeZone ?? '',
    startDate: league.startDate ?? '',
    endDate: league.endDate ?? '',
  }));
  const [operationId, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change(event) {
    const { name, value } = event.target;
    setSettings((previous) => ({ ...previous, [name]: value }));
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  function save(event) {
    event.preventDefault();
    void action.run(async () => {
      if (settings.endDate < settings.startDate)
        throw new Error('The last day must be on or after the first day.');
      try {
        new Intl.DateTimeFormat('en', { timeZone: settings.timeZone }).format(0);
      } catch (e) {
        if (!(e instanceof RangeError)) throw e;
        throw new Error('Enter a recognized time zone such as America/Los_Angeles.');
      }
      await client.saveSeasonSettings(
        league.id,
        league.seasonId,
        league.revision,
        settings,
        operationId
      );
      onSaved('Season calendar saved.');
    });
  }
  return (
    <section className="card local-panel">
      <h2>Season calendar</h2>
      <form onSubmit={save} className="local-fields">
        <fieldset disabled={action.busy} className="local-fields">
          <legend>
            {league.seasonName} {league.seasonYear}
          </legend>
          <label>
            League time zone
            <input
              type="text"
              name="timeZone"
              required
              value={settings.timeZone}
              onChange={change}
              placeholder="America/Los_Angeles"
            />
          </label>
          <label>
            First day of season
            <input
              type="date"
              name="startDate"
              required
              value={settings.startDate}
              onChange={change}
            />
          </label>
          <label>
            Last day of season
            <input
              type="date"
              name="endDate"
              min={settings.startDate || undefined}
              required
              value={settings.endDate}
              onChange={change}
            />
          </label>
          <Button type="submit">Save season calendar</Button>
        </fieldset>
        {action.error && <p role="alert">{action.error}</p>}
      </form>
    </section>
  );
}

function SeasonPicker({ league, client, onSaved }) {
  const [list, setList] = useState(null);
  const [attempt, setAttempt] = useState(0);
  const [readError, setReadError] = useState('');
  const [name, setName] = useState('');
  const [year, setYear] = useState('');
  const [chosen, setChosen] = useState(league.seasonId);
  const [operationId, setOperation] = useState(() => crypto.randomUUID());
  const action = useDesktopAction();
  function change() {
    setOperation(crypto.randomUUID());
    action.clearError();
  }
  useEffect(() => {
    let current = true;
    client
      .listSeasons(league.id)
      .then((result) => {
        if (
          result.leagueId !== league.id ||
          result.activeSeasonId !== league.seasonId ||
          result.revision !== league.revision
        )
          throw new Error(
            'The league changed while the seasons were opening. Reload the league before editing.'
          );
        if (current) setList(result);
      })
      .catch((cause) => {
        if (current) setReadError(cause.message || 'Could not open the seasons.');
      });
    return () => {
      current = false;
    };
  }, [client, league.id, league.revision, league.seasonId, attempt]);
  function create(event) {
    event.preventDefault();
    void action.run(async () => {
      await client.createSeason(
        league.id,
        league.revision,
        { seasonName: name.trim(), seasonYear: Number(year) },
        operationId
      );
      onSaved(name.trim() + ' created. Open it when you are ready.');
    });
  }
  return (
    <section className="card local-panel">
      <h2>League seasons</h2>
      {readError ? (
        <>
          <p role="alert">{readError}</p>
          <Button
            variant="secondary"
            onClick={() => {
              setReadError('');
              setAttempt((n) => n + 1);
            }}
          >
            Retry season list
          </Button>
          <Button variant="ghost" onClick={() => onSaved('League reloaded.')}>
            Reload league
          </Button>
        </>
      ) : list ? (
        <>
          <fieldset disabled={action.busy} className="local-fields">
            <label>
              Season to open
              <select
                value={chosen}
                onChange={(e) => {
                  setChosen(e.target.value);
                  change();
                }}
              >
                {list.seasons.map((s) => (
                  <option key={s.id} value={s.id}>
                    {s.name} · {s.seasonYear}
                    {s.status ? ' · ' + s.status : ''}
                    {s.id === league.seasonId ? ' (open)' : ''}
                  </option>
                ))}
              </select>
            </label>
            <Button
              variant="secondary"
              disabled={chosen === league.seasonId}
              onClick={() =>
                void action.run(async () => {
                  await client.setActiveSeason(league.id, chosen, league.revision, operationId);
                  onSaved('Selected season opened.');
                })
              }
            >
              Open selected season
            </Button>
          </fieldset>
          <form className="local-fields" onSubmit={create}>
            <fieldset disabled={action.busy} className="local-fields">
              <legend>Add a season</legend>
              <label>
                New season name
                <input
                  required
                  maxLength={160}
                  value={name}
                  onChange={(e) => {
                    setName(e.target.value);
                    change();
                  }}
                />
              </label>
              <label>
                New season year
                <input
                  type="number"
                  required
                  min="1900"
                  max="2200"
                  value={year}
                  onChange={(e) => {
                    setYear(e.target.value);
                    change();
                  }}
                />
              </label>
              <Button variant="secondary" type="submit">
                Create season
              </Button>
            </fieldset>
          </form>
        </>
      ) : (
        <p role="status">Reading seasons…</p>
      )}
      {action.error && <p role="alert">{action.error}</p>}
    </section>
  );
}

export default function DesktopSeasonSettings({
  league,
  divisions,
  client,
  scheduleClient = undefined,
  playerCount = 0,
  onSaved,
}) {
  return (
    <div className="local-grid">
      {client.previewRollover && (
        <DesktopSeasonLifecycle league={league} client={client} onSaved={onSaved} />
      )}
      {client.saveSeasonCutoff && (
        <DesktopSeasonRules
          league={league}
          client={client}
          playerCount={playerCount}
          onSaved={onSaved}
        />
      )}
      <SeasonCalendar
        key={'calendar' + league.seasonId}
        league={league}
        client={client}
        onSaved={onSaved}
      />
      <SeasonPicker
        key={'seasons' + league.seasonId}
        league={league}
        client={client}
        onSaved={onSaved}
      />
      <section className="card local-panel">
        <h2>Division eligibility</h2>
        {divisions.length ? (
          divisions.map((d) => (
            <DivisionBand
              key={[d.id, d.name, d.gender_policy].join(':')}
              division={d}
              league={league}
              client={client}
              onSaved={onSaved}
            />
          ))
        ) : (
          <p>Add a division or import registrations with division names.</p>
        )}
      </section>
      {scheduleClient && divisions.length > 0 && (
        <section className="card local-panel">
          <h2>Division scheduling</h2>
          {divisions.map((division) => (
            <DesktopDivisionScheduleRules
              key={division.id}
              division={division}
              league={league}
              client={scheduleClient}
              onSaved={onSaved}
            />
          ))}
        </section>
      )}
    </div>
  );
}
