/**
 * 8.6 3b PR 10: the read-only practice repair recommendation panel.
 *
 * Every witness enumerates its subjects from the INPUT snapshot (the rows the
 * fake client serves), never from what the panel rendered. Synthetic data
 * only: no real venue, club, person or coordinate.
 */
import React from 'react';
import { describe, it, expect, vi, beforeEach } from 'vitest';
import { cleanup, render, screen, fireEvent, within, waitFor } from '@testing-library/react';

const h = vi.hoisted(() => ({
  /** @type {Record<string, any[]>} */
  tables: {},
  /** @type {string|null} */
  fail: null,
  /** @type {Array<[string, string]>} */
  writes: [],
  /** @type {string[]} */
  reads: [],
  org: /** @type {any} */ ({}),
}));

vi.mock('../frontend/src/lib/supabaseClient.js', () => {
  const WRITES = ['insert', 'update', 'upsert', 'delete'];
  const from = (table) => {
    let rows = h.tables[table] ?? [];
    const q = {
      select: () => q,
      eq: (col, val) => {
        // An embedded filter (`teams.divisions.season_settings_id`) is the
        // server's; every served row is in the season.
        if (!col.includes('.')) rows = rows.filter((r) => String(r[col]) === String(val));
        return q;
      },
      order: () => q,
      range: (lo, hi) => {
        h.reads.push(table);
        return Promise.resolve(
          h.fail === table
            ? { data: null, error: { message: `${table}: permission denied` } }
            : { data: rows.slice(lo, hi + 1), error: null }
        );
      },
    };
    for (const method of WRITES) {
      q[method] = () => {
        h.writes.push([table, method]);
        return q;
      };
    }
    return q;
  };
  const supabase = {
    from,
    rpc: (name) => {
      if (name === 'get_season_availability_exclusions') {
        h.reads.push(`rpc:${name}`);
        return Promise.resolve({
          data: { gameSlots: [], practiceSlots: [], blackouts: [] },
          error: null,
        });
      }
      // 8.6 3b PR 11c: the loader reads the writer fingerprint first. It is
      // a read (STABLE, SECURITY INVOKER); any other RPC is counted a write.
      if (name === 'practice_schedule_fingerprint') {
        h.reads.push(`rpc:${name}`);
        return Promise.resolve({ data: '0123456789abcdef0123456789abcdef', error: null });
      }
      h.writes.push(['rpc', name]);
      return Promise.resolve({ data: null, error: null });
    },
  };
  return { supabase };
});

vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  useOrganization: () => h.org,
}));

import PracticeRepairPanel from '../frontend/src/components/scheduling/PracticeRepairPanel.jsx';
import PracticeEnactDialog from '../frontend/src/components/scheduling/PracticeEnactDialog.jsx';
import { pastSunsetText, sunsetUnknownText } from '../frontend/src/utils/practiceRepairPanel.js';
import PracticeRepairLauncher from '../frontend/src/components/scheduling/PracticeRepairLauncher.jsx';
import { PRACTICE_TBD_REASON } from '@squadlogic/core/practice/index.js';

/* -- synthetic rows ------------------------------------------------------- */
const uuid = (n) => `00000000-0000-4000-8000-${String(n).padStart(12, '0')}`;
const ORG = uuid(1);
const SEASON = uuid(2);
const LOC = uuid(101);
const [F1, F2] = [uuid(201), uuid(202)];
const [T1, T2, T3] = [uuid(301), uuid(302), uuid(303)];
const [SL1, SL2, SL3, SL4] = [uuid(501), uuid(502), uuid(503), uuid(504)];
const [A1, A2, A3] = [uuid(601), uuid(602), uuid(603)];
const RANGE = '[2026-09-01,2026-12-01)';

const slot = (id, field, day, start, end) => ({
  id,
  organization_id: ORG,
  field_id: field,
  field_subunit_id: null,
  day_of_week: day,
  start_time: start,
  end_time: end,
  valid_from: '2026-09-01',
  valid_until: '2026-11-30',
});
const assignment = (id, team, slotId) => ({
  id,
  organization_id: ORG,
  team_id: team,
  practice_slot_id: slotId,
  effective_date_range: RANGE,
  source: 'auto',
});

/** F1 is the ground lost. SL2 is 90 minutes, a length nothing else offers. */
function seed({ coordinates = false, lit = false, locationId = LOC } = {}) {
  h.tables = {
    locations: [
      {
        id: locationId,
        organization_id: ORG,
        name: 'Venue One',
        lighting_available: lit,
        latitude: coordinates ? '40.00' : null,
        longitude: coordinates ? '-75.00' : null,
      },
    ],
    fields: [
      {
        id: F1,
        organization_id: ORG,
        location_id: locationId,
        name: 'Pitch 1',
        effective_to: null,
      },
      {
        id: F2,
        organization_id: ORG,
        location_id: locationId,
        name: 'Pitch 2',
        effective_to: null,
      },
    ],
    field_subunits: [],
    practice_slots: [
      slot(SL1, F1, 'mon', '17:00:00', '18:00:00'),
      slot(SL2, F1, 'wed', '17:00:00', '18:30:00'),
      slot(SL3, F2, 'mon', '17:00:00', '18:00:00'),
      slot(SL4, F2, 'wed', '18:00:00', '19:00:00'),
    ],
    practice_assignments: [
      assignment(A1, T1, SL1),
      assignment(A2, T2, SL2),
      assignment(A3, T3, SL4),
    ],
    teams: [
      { id: T1, organization_id: ORG, name: 'Team One' },
      { id: T2, organization_id: ORG, name: 'Team Two' },
      { id: T3, organization_id: ORG, name: 'Team Three' },
    ],
    team_coach_assignments: [],
    coach_practice_preferences: [],
  };
}

/**
 * A mixed estate: F1's venue has coordinates, F2's venue has none (unlit, no table row), so the
 * calendar is passed and only F2's sunset is unknown.
 */
const LOC2 = uuid(102);
function seedMixed() {
  seed({ coordinates: true, lit: false });
  h.tables.locations.push({
    id: LOC2,
    organization_id: ORG,
    name: 'Venue Two',
    lighting_available: false,
    latitude: null,
    longitude: null,
  });
  h.tables.fields = h.tables.fields.map((f) => (f.id === F2 ? { ...f, location_id: LOC2 } : f));
}

const RETIRE_F1 = { kind: 'retirement', field: { id: F1, effective_to: '2026-10-14' } };
const BLACKOUT_F1 = {
  kind: 'blackout',
  blackout: {
    id: 'draft',
    field_id: F1,
    location_id: null,
    blackout_from: '2026-10-05',
    blackout_until: '2026-10-11',
    start_minutes: null,
    end_minutes: null,
    reason: 'maintenance',
  },
};

/**
 * The displaced series, from the SNAPSHOT: every row whose slot is on the
 * lost field. (Each runs the whole season, so each meets any window.)
 */
function displacedFromSnapshot() {
  const lost = new Set(h.tables.practice_slots.filter((s) => s.field_id === F1).map((s) => s.id));
  return h.tables.practice_assignments
    .filter((row) => lost.has(row.practice_slot_id))
    .map((row) => row.id)
    .sort();
}

const renderedIds = () =>
  screen
    .getAllByTestId('practice-repair-window')
    .map((row) => row.getAttribute('data-assignment-id'));

/** @param {Object} [loss] */
async function openPanel(loss = /** @type {Object} */ (RETIRE_F1)) {
  render(<PracticeRepairPanel loss={loss} subject="Pitch 1" />);
  await screen.findByTestId('practice-repair-count');
}

beforeEach(() => {
  h.fail = null;
  h.writes = [];
  h.reads = [];
  h.org = {
    currentOrganization: { id: ORG },
    currentSeasonSetting: { id: SEASON, timezone: 'America/New_York' },
    orgMember: { role: 'admin' },
  };
  seed();
});

describe('practice repair panel :: every displaced series-window, once', () => {
  it('renders exactly the snapshot-derived displaced set, each once (retirement)', async () => {
    await openPanel();
    const expected = displacedFromSnapshot();
    // Meta-assertion: the fixture displaces more than one series.
    expect(expected.length).toBe(2);
    const ids = renderedIds();
    expect(ids.length).toBe(expected.length);
    expect([...ids].sort()).toEqual(expected);
    expect(screen.getByTestId('practice-repair-count')).toHaveTextContent(
      '2 practice series-windows'
    );
  });

  it('renders exactly the snapshot-derived displaced set, each once (blackout)', async () => {
    await openPanel(BLACKOUT_F1);
    const ids = renderedIds();
    expect(ids.length).toBe(displacedFromSnapshot().length);
    expect([...ids].sort()).toEqual(displacedFromSnapshot());
  });
});

describe('practice repair panel :: TIME TBD is never hidden', () => {
  it('shows every TIME TBD window with its reason', async () => {
    await openPanel();
    // From the snapshot: A2's slot is the only 90-minute shape in the plan,
    // so nothing can re-home it -- it must be TIME TBD, and shown.
    const ninetyMinute = h.tables.practice_assignments.filter(
      (row) => row.practice_slot_id === SL2
    );
    expect(ninetyMinute.length).toBe(1);
    for (const row of ninetyMinute) {
      const tr = screen
        .getAllByTestId('practice-repair-window')
        .find((el) => el.getAttribute('data-assignment-id') === row.id);
      expect(tr).toBeDefined();
      const tbd = within(/** @type {HTMLElement} */ (tr)).getByTestId('practice-repair-time-tbd');
      expect(tbd).toHaveAttribute('data-tbd-reason', PRACTICE_TBD_REASON.NO_LEGAL_SLOT_AT_VENUE);
      expect(tbd).toHaveTextContent('TIME TBD');
      expect(tbd).toHaveTextContent(/no free, legal slot/);
    }
  });

  // 3b PR 11d-1: the readers apply exceptions, so a blackout window is no
  // longer refused for lying inside its series; every window is still shown.
  it('shows every blackout window, TBD or not, with no inside-the-series refusal', async () => {
    await openPanel(BLACKOUT_F1);
    const subjects = displacedFromSnapshot();
    expect(subjects.length).toBeGreaterThan(0);
    for (const id of subjects) {
      const tr = screen
        .getAllByTestId('practice-repair-window')
        .find((el) => el.getAttribute('data-assignment-id') === id);
      expect(tr, id).toBeTruthy();
      const refused = within(/** @type {HTMLElement} */ (tr)).queryAllByTestId(
        'practice-repair-save-refused'
      );
      expect(refused, id).toHaveLength(0);
    }
  });
});

describe('practice repair panel :: decline and undo', () => {
  it('decline changes the render, stamps LOCAL, and undo restores it', async () => {
    await openPanel();
    const table = () => screen.getByTestId('practice-repair-rows').textContent;
    const before = table();
    const a1 = () =>
      screen
        .getAllByTestId('practice-repair-window')
        .find((el) => el.getAttribute('data-assignment-id') === A1);
    // A1 is placed (the witness needs something to decline).
    expect(
      within(/** @type {HTMLElement} */ (a1())).getByTestId('practice-repair-to')
    ).toBeTruthy();
    expect(screen.queryByTestId('practice-repair-local')).toBeNull();

    fireEvent.click(
      screen.getByRole('button', { name: 'Decline the recommendation for Team One' })
    );
    expect(table()).not.toBe(before);
    const declined = within(/** @type {HTMLElement} */ (a1())).getByTestId(
      'practice-repair-time-tbd'
    );
    expect(declined).toHaveAttribute('data-tbd-reason', PRACTICE_TBD_REASON.DECLINED);
    expect(screen.getByTestId('practice-repair-local')).toHaveAttribute(
      'data-reason-code',
      'PRACTICE_REPAIR_RECOMMENDATION_LOCAL'
    );
    // Every window is still there after a decline.
    expect([...renderedIds()].sort()).toEqual(displacedFromSnapshot());

    fireEvent.click(screen.getByRole('button', { name: /^Undo the decline of .* for Team One$/ }));
    expect(table()).toBe(before);
    // The stamp stays: the result is still locally repaired, not proven optimal.
    expect(screen.getByTestId('practice-repair-local')).toHaveTextContent(/2 declines or undos/);
  });
});

describe('practice repair panel :: a failed read shows no recommendations', () => {
  for (const table of [
    'practice_slots',
    'locations',
    'practice_assignments',
    'teams',
    'field_closures',
  ]) {
    it(`fails loudly when ${table} cannot be read`, async () => {
      h.fail = table;
      render(<PracticeRepairPanel loss={RETIRE_F1} subject="Pitch 1" />);
      const alert = await screen.findByRole('alert');
      expect(alert).toHaveTextContent(table);
      // Meta-assertion: the failing table was actually asked for.
      expect(h.reads).toContain(table);
      expect(screen.queryAllByTestId('practice-repair-window')).toHaveLength(0);
      expect(screen.queryByTestId('practice-repair-rows')).toBeNull();
    });
  }

  it('refuses a snapshot the adapter refuses (a non-uuid location), with no partial panel', async () => {
    seed({ locationId: 'loc-not-a-uuid' });
    render(<PracticeRepairPanel loss={RETIRE_F1} subject="Pitch 1" />);
    const alert = await screen.findByRole('alert');
    expect(alert).toHaveTextContent(/not a uuid/);
    expect(screen.queryAllByTestId('practice-repair-window')).toHaveLength(0);
  });
});

describe('practice repair panel :: daylight', () => {
  it('shows DAYLIGHT_UNCHECKED, at compromise, when no venue has coordinates', async () => {
    // From the snapshot: no location carries coordinates.
    expect(h.tables.locations.every((l) => l.latitude === null)).toBe(true);
    await openPanel();
    const finding = screen
      .getByTestId('practice-repair-findings')
      .querySelector('[data-reason-code="PRACTICE_REPAIR_DAYLIGHT_UNCHECKED"]');
    expect(finding).not.toBeNull();
    expect(finding).toHaveAttribute('data-severity', 'compromise');
    expect(screen.getByTestId('practice-repair-daylight-why')).toHaveTextContent(
      'no venue has coordinates'
    );
  });

  it('control: with coordinates (lit ground) the calendar is passed and nothing is unchecked', async () => {
    seed({ coordinates: true, lit: true });
    await openPanel();
    expect(
      screen
        .getByTestId('practice-repair-findings')
        .querySelector('[data-reason-code="PRACTICE_REPAIR_DAYLIGHT_UNCHECKED"]')
    ).toBeNull();
    expect(screen.queryByTestId('practice-repair-daylight-why')).toBeNull();
  });

  it('shows the undeclared lighting overrides rather than assuming none', async () => {
    await openPanel();
    expect(screen.getByTestId('practice-repair-lighting-declared')).toHaveTextContent(
      /no portable-lighting windows supplied/
    );
  });
});

describe('practice repair panel :: past sunset is shown, not hidden', () => {
  // Past sunset is flagged, never blocked (owner, 2026-10-27): a recommendation that runs past it is
  // kept, and the admin must see its flag, its first date and the minutes over before enacting.
  it('shows the flag on a recommendation that ends past sunset, and not on one that does not', async () => {
    seed({ coordinates: true, lit: false });
    await openPanel();
    const rows = screen.getAllByTestId('practice-repair-window');
    const flagged = rows.filter((row) => within(row).queryByTestId('practice-repair-past-sunset'));
    // T1's Monday 17:00-18:00 re-home ends past a November sunset at 40 degrees north.
    expect(flagged.map((row) => row.getAttribute('data-assignment-id'))).toContain(A1);
    const note = within(flagged[0]).getByTestId('practice-repair-past-sunset');
    expect(note).toHaveTextContent(
      /Runs past sunset from 2026-1\d-\d\d: it ends 18:00, \d+ minutes? after/
    );
    expect(note).toHaveTextContent('flagged, not blocked');
    // Control: with lit ground nothing is flagged.
    cleanup();
    seed({ coordinates: true, lit: true });
    await openPanel();
    expect(screen.queryAllByTestId('practice-repair-past-sunset')).toHaveLength(0);
  });

  it('words the flag from the recommendation alone, and says nothing without one', () => {
    expect(pastSunsetText({})).toBeNull();
    expect(
      pastSunsetText({
        daylightPastSunset: { date: '2026-11-03', endMinutes: 1080, limitMinutes: 1010, dates: 4 },
      })
    ).toBe(
      'Runs past sunset from 2026-11-03: it ends 18:00, 70 minutes after the latest allowed (16:50), on 4 dates. It is flagged, not blocked: check it before you enact it.'
    );
    expect(
      pastSunsetText({
        daylightPastSunset: { date: '2026-11-03', endMinutes: 1011, limitMinutes: 1010, dates: 1 },
      })
    ).toMatch(/1 minute after the latest allowed \(16:50\), on 1 date\./);
  });

  it('the confirmation dialog shows the flag before the override is accepted', () => {
    const text = pastSunsetText({
      daylightPastSunset: { date: '2026-11-03', endMinutes: 1080, limitMinutes: 1010, dates: 4 },
    });
    const props = {
      open: true,
      heading: 'Enact: Pitch 1 retires',
      lead: 'Move Team One off Pitch 1',
      stored: '2026-10-14',
      teams: [{ id: T1, name: 'Team One' }],
      rows: [],
      replacement: 'Mon 17:00 · Pitch 2, from 2026-10-15 to 2026-11-30',
      affected: 0,
      busy: false,
      notice: null,
      blocked: null,
      onConfirm: () => {},
      onClose: () => {},
    };
    const { unmount } = render(<PracticeEnactDialog {...props} pastSunset={text} />);
    expect(screen.getByTestId('practice-enact-past-sunset')).toHaveTextContent(
      'Past sunset. Runs past sunset from 2026-11-03'
    );
    unmount();
    render(<PracticeEnactDialog {...props} />);
    expect(screen.queryByTestId('practice-enact-past-sunset')).toBeNull();
  });
});

describe('practice repair panel :: an unknown sunset is shown, not hidden', () => {
  // An unknown sunset is flagged, never refused (owner, 2026-11-02): a recommendation onto ground
  // whose sunset nothing says is kept, and the admin must see the flag before enacting it.
  const unknownRows = () =>
    screen
      .getAllByTestId('practice-repair-window')
      .filter((row) => within(row).queryByTestId('practice-repair-sunset-unknown'));

  it('shows the flag on a recommendation onto a venue with no coordinates, and the finding', async () => {
    seedMixed();
    // From the snapshot: F2's venue has no coordinates and F1's has; the lost ground is F1.
    expect(h.tables.locations.filter((l) => l.latitude === null).map((l) => l.id)).toEqual([LOC2]);
    await openPanel();
    const flagged = unknownRows();
    // T1's Monday 17:00 can only go to F2 (the other venue), whose sunset is unknown.
    expect(flagged.map((row) => row.getAttribute('data-assignment-id'))).toEqual([A1]);
    const note = within(flagged[0]).getByTestId('practice-repair-sunset-unknown');
    expect(note).toHaveTextContent(
      /Sunset unknown from 2026-1\d-\d\d: the venue has no coordinates, so it cannot be shown to end by sunset, on \d+ dates\./
    );
    expect(note).toHaveTextContent('flagged, not blocked');
    expect(note).toHaveTextContent("set the venue's coordinates");
    expect(within(note).getByText('Sunset unknown')).toHaveClass('badge');
    // Unknown is not past sunset: the other flag is not on it.
    expect(within(flagged[0]).queryByTestId('practice-repair-past-sunset')).toBeNull();
    // It is placed, not TIME TBD for daylight, and the finding names it as kept and flagged.
    expect(within(flagged[0]).getByTestId('practice-repair-to')).toHaveTextContent('Pitch 2');
    expect(within(flagged[0]).queryByTestId('practice-repair-time-tbd')).toBeNull();
    const finding = screen
      .getByTestId('practice-repair-findings')
      .querySelector('[data-reason-code="PRACTICE_REPAIR_CANDIDATES_SUNSET_UNKNOWN"]');
    expect(finding).not.toBeNull();
    expect(finding).toHaveAttribute('data-severity', 'compromise');
    expect(finding).toHaveTextContent('kept and flagged');
    expect(screen.queryByTestId('practice-repair-daylight-why')).toBeNull();
  });

  it('shows nothing when every venue has coordinates, or when none does (daylight unchecked)', async () => {
    seed({ coordinates: true, lit: false });
    await openPanel();
    expect(screen.queryAllByTestId('practice-repair-sunset-unknown')).toHaveLength(0);
    cleanup();
    seed();
    await openPanel();
    expect(screen.queryAllByTestId('practice-repair-sunset-unknown')).toHaveLength(0);
    expect(screen.getByTestId('practice-repair-daylight-why')).toBeInTheDocument();
  });

  it('words the flag from the recommendation alone, and says nothing without one', () => {
    expect(sunsetUnknownText({})).toBeNull();
    expect(sunsetUnknownText(null)).toBeNull();
    expect(
      sunsetUnknownText({
        daylightSunsetUnknown: {
          date: '2026-10-19',
          cause: 'venue-coordinates-missing',
          occurrences: 6,
        },
      })
    ).toBe(
      "Sunset unknown from 2026-10-19: the venue has no coordinates, so it cannot be shown to end by sunset, on 6 dates. It is flagged, not blocked: check it before you enact it, or set the venue's coordinates."
    );
    expect(
      sunsetUnknownText({
        daylightSunsetUnknown: {
          date: '2026-10-19',
          cause: 'sunset-not-computable',
          occurrences: 1,
        },
      })
    ).toMatch(/there is no sunset at that latitude on some dates, so .* on 1 date\./);
    // A cause nothing here knows is not invented.
    expect(
      sunsetUnknownText({
        daylightSunsetUnknown: { date: '2026-10-19', cause: null, occurrences: 2 },
      })
    ).toMatch(/: no sunset is known there, so/);
  });

  it('the confirmation dialog shows the flag before the override is accepted, beside the other one', () => {
    const unknown = sunsetUnknownText({
      daylightSunsetUnknown: {
        date: '2026-10-19',
        cause: 'venue-coordinates-missing',
        occurrences: 6,
      },
    });
    const past = pastSunsetText({
      daylightPastSunset: { date: '2026-11-03', endMinutes: 1080, limitMinutes: 1010, dates: 4 },
    });
    const props = {
      open: true,
      heading: 'Enact: Pitch 1 retires',
      lead: 'Move Team One off Pitch 1',
      stored: '2026-10-14',
      teams: [{ id: T1, name: 'Team One' }],
      rows: [],
      replacement: 'Mon 17:00 · Pitch 2, from 2026-10-15 to 2026-11-30',
      affected: 0,
      busy: false,
      notice: null,
      blocked: null,
      onConfirm: () => {},
      onClose: () => {},
    };
    const { unmount } = render(<PracticeEnactDialog {...props} sunsetUnknown={unknown} />);
    const note = screen.getByTestId('practice-enact-sunset-unknown');
    expect(note).toHaveTextContent('Sunset unknown. Sunset unknown from 2026-10-19');
    expect(note).toHaveAttribute('role', 'note');
    expect(screen.queryByTestId('practice-enact-past-sunset')).toBeNull();
    unmount();
    // A candidate with both kinds of date shows both, each in its own note.
    const both = render(
      <PracticeEnactDialog {...props} pastSunset={past} sunsetUnknown={unknown} />
    );
    expect(screen.getByTestId('practice-enact-past-sunset')).toBeInTheDocument();
    expect(screen.getByTestId('practice-enact-sunset-unknown')).toBeInTheDocument();
    both.unmount();
    render(<PracticeEnactDialog {...props} />);
    expect(screen.queryByTestId('practice-enact-sunset-unknown')).toBeNull();
  });
});

describe('practice repair panel :: read-only', () => {
  it('makes no write call through the client: zero rpc/insert/update/upsert/delete', async () => {
    await openPanel();
    fireEvent.click(
      screen.getByRole('button', { name: 'Decline the recommendation for Team One' })
    );
    fireEvent.click(screen.getByRole('button', { name: /^Undo the decline of .* for Team One$/ }));
    // Meta-assertion: the client was exercised (every table read), so zero
    // writes is a measurement, not a spy nobody reached.
    for (const table of Object.keys(h.tables)) expect(h.reads).toContain(table);
    expect(h.writes).toEqual([]);
  });
});

describe('practice repair launcher', () => {
  it('opens the lazy panel for an admin, keyboard-operable, with aria-expanded', async () => {
    render(<PracticeRepairLauncher loss={RETIRE_F1} subject="Pitch 1" />);
    const button = screen.getByRole('button', { name: 'Show practice repair recommendations' });
    expect(button).toHaveAttribute('aria-expanded', 'false');
    expect(button.tagName).toBe('BUTTON');
    fireEvent.click(button);
    expect(button).toHaveAttribute('aria-expanded', 'true');
    await waitFor(() => expect(screen.getByTestId('practice-repair-panel')).toBeInTheDocument());
    await screen.findByTestId('practice-repair-count');
  });

  it('is disabled for a non-admin, with the reason beside it', () => {
    h.org = { ...h.org, orgMember: { role: 'coach' } };
    render(<PracticeRepairLauncher loss={RETIRE_F1} subject="Pitch 1" />);
    const button = screen.getByRole('button', { name: 'Show practice repair recommendations' });
    expect(button).toBeDisabled();
    expect(button).toHaveAttribute('aria-describedby', 'practice-repair-admin-only');
    expect(screen.getByText(/Only an organization admin/)).toBeInTheDocument();
  });
});

it('flags a rehome that would leave the team on different clocks on its paired days', async () => {
  const division = uuid(777);
  h.tables.divisions = [
    { id: division, organization_id: ORG, season_settings_id: SEASON, practices_per_week: 2 },
  ];
  h.tables.scoped_settings = [
    { id: uuid(778), organization_id: ORG, key: 'practice_pairs', value: ['mon-wed'] },
  ];
  h.tables.teams[0].division_id = division;
  h.tables.practice_assignments[2].team_id = T1;
  await openPanel();
  expect(screen.getByText(/This move breaks the team’s practice pair/)).toBeVisible();
});

it('judges each enact against the partner that is saved, even when the panel suggests moving both', async () => {
  const division = uuid(779);
  h.tables.divisions = [
    { id: division, organization_id: ORG, season_settings_id: SEASON, practices_per_week: 2 },
  ];
  h.tables.scoped_settings = [
    { id: uuid(780), organization_id: ORG, key: 'practice_pairs', value: ['mon-wed'] },
  ];
  h.tables.teams[0].division_id = division;
  h.tables.practice_assignments = [assignment(A1, T1, SL1), assignment(A2, T1, SL2)];
  h.tables.practice_slots = [
    slot(SL1, F1, 'mon', '17:00', '18:00'),
    slot(SL2, F1, 'wed', '17:00', '18:00'),
    slot(SL3, F2, 'mon', '17:00', '18:00'),
    slot(SL4, F2, 'wed', '17:00', '18:00'),
  ];
  await openPanel();
  expect(screen.getAllByText(/This move breaks the team’s practice pair/)).toHaveLength(2);
});

it.each([
  ['[2026-10-08,2026-10-14]', true],
  ['[2026-10-15,2026-10-21]', false],
])('reads the relocated weekday in its actual week for %s', async (window, broken) => {
  const division = uuid(777);
  const thirdPitch = uuid(203);
  h.tables.fields.push({ ...h.tables.fields[1], id: thirdPitch, name: 'Pitch 3' });
  h.tables.divisions = [
    { id: division, organization_id: ORG, season_settings_id: SEASON, practices_per_week: 2 },
  ];
  h.tables.scoped_settings = [
    { id: uuid(778), organization_id: ORG, key: 'practice_pairs', value: ['mon-wed'] },
  ];
  h.tables.teams[0].division_id = division;
  h.tables.practice_slots = [
    slot(SL1, F1, 'mon', '16:00', '17:00'),
    slot(SL3, F2, 'mon', '16:00', '17:00'),
    slot(SL2, F2, 'wed', '16:00', '17:00'),
    slot(SL4, thirdPitch, 'fri', '16:00', '17:00'),
  ];
  h.tables.practice_assignments = [assignment(A1, T1, SL1), assignment(A2, T1, SL2)];
  h.tables.practice_exceptions = [
    {
      id: uuid(71),
      organization_id: ORG,
      assignment_id: A2,
      withdrawn_at: null,
      kind: 'relocated',
      window,
      practice_slot_id: SL4,
      cause_kind: 'blackout',
      cause_id: uuid(72),
    },
  ];
  await openPanel({
    ...BLACKOUT_F1,
    blackout: { ...BLACKOUT_F1.blackout, blackout_until: '2026-10-05' },
  });
  expect(screen.getByTestId('practice-repair-to')).toHaveTextContent('Pitch 2');
  expect(!!screen.queryByText(/This move breaks the team.s practice pair/)).toBe(broken);
});
