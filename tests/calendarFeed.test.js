/**
 * The calendar feed families subscribe to (LIVE-5).
 *
 * ## What this file used to be, and why that mattered
 *
 * It re-declared `formatIcsDate` and the whole ICS generator **inside the test
 * file** and asserted against the copy. It passed for the entire life of
 * LIVE-5, during which every game in every family's calendar carried
 * `DTSTART:NaNNaNNaNTNaNNaNNaNZ` -- because the copy was never handed the bare
 * Postgres `time` value the real select returned, and the real select never
 * asked for a date to go with it. A test of a copy is not a test.
 *
 * The generator now lives in `supabase/functions/_shared/calendar/icsFeed.ts`
 * and this file imports it, so there is one implementation to be wrong.
 * `supabase/functions/_shared/tests/ics-feed_test.ts` runs the same module
 * under Deno, which is the runtime it ships to.
 *
 * ## The row shapes are the ones PostgREST returns
 *
 * `game_slots.start_time` is a Postgres `time` and arrives as `'16:00:00'`.
 * That is the exact value that produced the NaN, so it is the value these
 * fixtures use. A fixture carrying a convenient `'...Z'` string would test
 * nothing -- which is precisely how the suite stayed green.
 */

import fs from 'node:fs';
import path from 'node:path';
import { describe, it, expect } from 'vitest';
import {
  buildFeedEvents,
  UNPLACEABLE_CAUSES,
  dateRangeBounds,
  foldIcsLine,
  renderIcsCalendar,
  summariseNotes,
  summariseUnplaceable,
  sanitizeIcsValue,
} from '../supabase/functions/_shared/calendar/icsFeed.ts';
import {
  describeScheduleTbdReason,
  SCHEDULE_TBD_STORED_GAME_REASONS,
} from '../packages/core/src/scheduleTbd.js';
import { composeTeamFeed } from '../supabase/functions/_shared/calendar/teamFeed.ts';
import {
  CURRENT_RUNS,
  CALENDAR_GAMES,
  exerciseOf,
  fakeClient,
  feedProblems,
  parseIcs,
  SAVED_GAMES,
  savedGameIdsOf,
  SEED,
  seedRange,
  seedWeekdays,
  shiftWindows,
} from '../supabase/functions/_shared/tests/feed-exceptions-seed.ts';

const NOW = new Date('2025-01-01T12:00:00Z');

/** A `game_slots` row exactly as the function's select returns one. */
function gameRow(overrides = {}) {
  return {
    id: 'game-1',
    game_slots: {
      slot_date: '2026-11-07',
      start_time: '16:00:00',
      end_time: '17:30:00',
      start: null,
      end: null,
      fields: { name: 'Field 1A', locations: { name: 'North Park' } },
      ...overrides,
    },
  };
}

/**
 * A `practice_assignments` row exactly as the function's select returns one.
 *
 * `effective_date_range` is a Postgres `daterange`, and PostgREST renders it in
 * its canonical `[inclusive,exclusive)` form. That literal spelling is the
 * fixture because it is what broke the code (see the infinite-loop case below);
 * a bracket-free convenience string would test nothing.
 */
function practiceRow(overrides = {}, rowOverrides = {}) {
  return {
    id: 'practice-1',
    effective_date_range: '[2026-11-02,2026-11-17)',
    practice_slots: {
      day_of_week: 'tue',
      start_time: '17:00:00',
      end_time: '18:30:00',
      fields: { name: 'Field 2B', locations: { name: 'South Park' } },
      ...overrides,
    },
    ...rowOverrides,
  };
}

const render = (events, timezone) =>
  renderIcsCalendar({ orgName: 'Test Org', teamName: 'Tigers', timezone, events, now: NOW });

/**
 * Narrow a `FeedEvent` to the placed arm, asserting the discriminant on the
 * way. `checkJs` will not let `.dtstart` be read off the union, and that is the
 * point of the union -- so every read of a time here also states that the event
 * was placed at all.
 *
 * @param {import('../supabase/functions/_shared/calendar/icsFeed.ts').FeedEvent} ev
 * @returns {import('../supabase/functions/_shared/calendar/icsFeed.ts').TimedEvent}
 */
function timed(ev) {
  expect(ev?.kind).toBe('timed');
  return /** @type {import('../supabase/functions/_shared/calendar/icsFeed.ts').TimedEvent} */ (ev);
}

/**
 * The other arm: an event carrying a reason code instead of an instant.
 *
 * @param {import('../supabase/functions/_shared/calendar/icsFeed.ts').FeedEvent} ev
 * @returns {import('../supabase/functions/_shared/calendar/icsFeed.ts').UnplaceableEvent}
 */
function tbd(ev) {
  expect(ev?.kind).toBe('unplaceable');
  return /** @type {import('../supabase/functions/_shared/calendar/icsFeed.ts').UnplaceableEvent} */ (
    ev
  );
}

describe('LIVE-5 — the NaN DTSTART every family subscribed to', () => {
  it('composes a bare Postgres `time` into a real instant instead of Invalid Date', () => {
    // The literal defect: `new Date('16:00:00')` is Invalid Date. Asserted here
    // so the fixture is provably the shape that broke, not a convenient one.
    expect(Number.isNaN(new Date('16:00:00').getTime())).toBe(true);

    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow()],
    });

    expect(events).toHaveLength(1);
    // 2026-11-07 16:00 New York is EST (-05:00) — DST ended on Nov 1.
    expect(timed(events[0]).dtstart).toBe('20261107T210000Z');
    expect(timed(events[0]).dtend).toBe('20261107T223000Z');
  });

  it('emits no NaN anywhere in the rendered calendar', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow(), gameRow({})],
      practices: [practiceRow()],
    });
    const ics = render(events, 'America/New_York');

    // The meta-assertion: a calendar with no events could not contain NaN
    // either, so the absence only means something once events are present.
    expect(events.length).toBeGreaterThan(3);
    expect(ics).not.toMatch(/NaN/);
    expect((ics.match(/DTSTART/g) ?? []).length).toBe(events.length);
  });

  it('prefers the timestamptz pair when the row carries one — the sibling contract', () => {
    // `normalizeGameSlot` in GameSchedulingPage reads `start` first and falls
    // back to `slot_date` + `start_time`. Same order here, deliberately.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [
        gameRow({
          start: '2026-11-07T19:00:00-05:00',
          end: '2026-11-07T20:30:00-05:00',
        }),
      ],
    });
    expect(timed(events[0]).dtstart).toBe('20261108T000000Z');
  });

  it('places a game that has only the timestamptz pair, with no wall columns', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [
        gameRow({
          slot_date: null,
          start_time: null,
          end_time: null,
          start: '2026-06-13T13:30:00Z',
          end: '2026-06-13T15:00:00Z',
        }),
      ],
    });
    expect(timed(events[0]).dtstart).toBe('20260613T133000Z');
  });
});

describe('LIVE-5 — the calendar timezone was never the season is', () => {
  it('names the season zone in X-WR-TIMEZONE, whatever zone that is', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'Australia/Lord_Howe',
      games: [gameRow()],
    });
    const ics = render(events, 'Australia/Lord_Howe');
    expect(ics).toContain('X-WR-TIMEZONE:Australia/Lord_Howe');
    expect(ics).not.toContain('America/New_York');
    // +11:00 in November, so 16:00 local is 05:00Z the same day.
    expect(ics).toContain('DTSTART:20261107T050000Z');
  });

  it('emits NO X-WR-TIMEZONE when the season has none, rather than guessing Eastern', () => {
    const events = buildFeedEvents({ teamName: 'Tigers', timezone: null, games: [gameRow()] });
    const ics = render(events, null);
    expect(ics).not.toContain('X-WR-TIMEZONE');
    expect(ics).not.toContain('America/New_York');
  });

  it('shifts with the zone — the control that proves the zone is read at all', () => {
    const at = (tz) =>
      timed(buildFeedEvents({ teamName: 'Tigers', timezone: tz, games: [gameRow()] })[0]).dtstart;
    const east = at('America/New_York');
    const west = at('America/Los_Angeles');
    expect(east).not.toBe(west);
    expect(east).toBe('20261107T210000Z');
    expect(west).toBe('20261108T000000Z');
  });
});

describe('LIVE-5 — the practice arm no longer asserts the club practises in UTC', () => {
  it('composes each occurrence on the season clock, not by appending Z', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      practices: [practiceRow()],
    });

    // 2026-11-02 is a Monday, so the first Tuesday in range is the 3rd; the
    // range's upper bound is exclusive, so the 17th is out.
    expect(events.map((e) => e.uid)).toEqual(['practice-1_2026-11-03', 'practice-1_2026-11-10']);
    // 17:00 EST is 22:00Z. The old code emitted 17:00Z — a five-hour error.
    expect(timed(events[0]).dtstart).toBe('20261103T220000Z');
    expect(timed(events[0]).dtstart).not.toBe('20261103T170000Z');
  });

  it('follows the offset across a DST boundary within one recurrence', () => {
    // 2026-10-27 and 2026-11-03 are both Tuesdays, either side of the Nov 1
    // fall-back. A fixed offset would place them at the same UTC hour; the
    // `Z`-appending code placed both at 17:00Z.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      practices: [practiceRow({}, { effective_date_range: '[2026-10-26,2026-11-05)' })],
    });
    expect(events.map((e) => timed(e).dtstart)).toEqual(['20261027T210000Z', '20261103T220000Z']);
  });
});

describe('the daterange the practice arm never actually parsed', () => {
  it('reads a canonical [inclusive,exclusive) daterange', () => {
    // The old `replace(/[[]()]/g, '')` is not the character class it looks
    // like: `[[]` is a class containing `[`, `()` is an empty group and `]` is
    // a literal, so the pattern matches the two-character string "[]" and
    // strips nothing. Asserted here so the claim is checkable, not folklore.
    expect('[2026-11-02,2026-11-17)'.replace(/[[]()]/g, '')).toBe('[2026-11-02,2026-11-17)');

    expect(dateRangeBounds('[2026-11-02,2026-11-17)')).toEqual({
      first: '2026-11-02',
      last: '2026-11-16',
    });
    expect(dateRangeBounds('[2026-11-02,2026-11-16]')).toEqual({
      first: '2026-11-02',
      last: '2026-11-16',
    });
    expect(dateRangeBounds('(2026-11-01,2026-11-17)')).toEqual({
      first: '2026-11-02',
      last: '2026-11-16',
    });
  });

  it('refuses a range it cannot read rather than looping on an Invalid Date', () => {
    // On main this was an INFINITE LOOP, not a wrong answer: the unstripped
    // `[` made `new Date('[2026-11-02T12:00:00Z')` invalid, `getUTCDay()` NaN,
    // and `while (NaN !== targetDay)` never terminated — so every team with a
    // practice assignment hung the feed until the isolate was killed. This
    // test completing at all is the assertion.
    for (const range of [
      '',
      'garbage',
      '[not-a-date,2026-11-17)',
      '[2026-11-17,2026-11-02)',
      // A `daterange` has no NOT NULL upper bound, so this is storable today.
      '[2026-11-02,)',
    ]) {
      expect(dateRangeBounds(range)).toBeNull();
      const events = buildFeedEvents({
        teamName: 'Tigers',
        timezone: 'America/New_York',
        practices: [practiceRow({}, { effective_date_range: range })],
      });
      // Reported, not dropped: no occurrences, but one entry saying why.
      expect(events).toHaveLength(1);
      expect(tbd(events[0]).code).toBe('PRACTICE_RANGE_UNREADABLE');
      expect(tbd(events[0]).date).toBeNull();
      // ...and with no day to put it on, no VEVENT is written — only the count.
      const ics = render(events, 'America/New_York');
      expect(ics).not.toContain('BEGIN:VEVENT');
      expect(ics).toContain('X-WR-CALDESC:');
    }
  });

  it('control: the same rows with a readable range DO produce occurrences', () => {
    // Without this, the case above is satisfied by a builder that returns
    // nothing for any input.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      practices: [practiceRow()],
    });
    expect(events.length).toBeGreaterThan(0);
  });
});

describe('LIVE-5 — an event that cannot be placed says so', () => {
  it('becomes an all-day TIME TBD VEVENT carrying its reason code', () => {
    const events = buildFeedEvents({ teamName: 'Tigers', timezone: null, games: [gameRow()] });
    expect(tbd(events[0]).code).toBe('SEASON_TIMEZONE_MISSING');

    const ics = render(events, null);
    expect(ics).toContain('DTSTART;VALUE=DATE:20261107');
    expect(ics).toContain('DTEND;VALUE=DATE:20261108');
    expect(ics).toContain('SUMMARY:TIME TBD - Game: Tigers');
    expect(ics).toContain('STATUS:TENTATIVE');
    expect(ics).toContain('SEASON_TIMEZONE_MISSING');
    // An all-day event carries no time-of-day, which is the whole point.
    expect(ics).not.toMatch(/DTSTART:\d{8}T/);
  });

  it('refuses a spring-forward game rather than composing one of the two readings', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow({ slot_date: '2026-03-08', start_time: '02:30:00', end_time: '04:00:00' })],
    });
    expect(tbd(events[0]).code).toBe('WALL_TIME_NONEXISTENT');
  });

  it('places every other Sunday of a weekly series and reports only the spring-forward one (TG-3)', () => {
    // A series that starts the Sunday before the change: 2026-03-08 02:30 does
    // not exist in America/Los_Angeles, the other three Sundays do. The gap
    // date is the one refused, by name and by date; none of the others is lost.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/Los_Angeles',
      practices: [
        practiceRow(
          { day_of_week: 'sun', start_time: '02:30:00', end_time: '03:30:00' },
          { effective_date_range: '[2026-03-01,2026-03-29)' }
        ),
      ],
    });
    expect(events.map((ev) => ev.kind)).toEqual(['timed', 'unplaceable', 'timed', 'timed']);
    expect(timed(events[0]).dtstart).toBe('20260301T103000Z');
    expect(tbd(events[1]).date).toBe('2026-03-08');
    expect(tbd(events[1]).code).toBe('WALL_TIME_NONEXISTENT');
    // After the change the same 02:30 wall time is PDT (UTC-7).
    expect(timed(events[2]).dtstart).toBe('20260315T093000Z');
    expect(timed(events[3]).dtstart).toBe('20260322T093000Z');
  });

  it('writes no VEVENT at all when not even the day is known', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow({ slot_date: null, start_time: null, end_time: null })],
    });
    expect(tbd(events[0]).date).toBeNull();

    const ics = render(events, 'America/New_York');
    expect(ics).not.toContain('BEGIN:VEVENT');
    // ...but it is still counted where a subscriber can see it.
    expect(ics).toContain('X-WR-CALDESC:');
    expect(ics).toContain('1 of 1 events have no confirmed time');
  });

  it('collapses the description by reason code, not by event', () => {
    // The GAP-30 post-merge review found `describeUnplaceableSlots` bucketing
    // on a message that embedded each slot's own date, so 400 slots produced
    // 400 lines and a 66 KB paragraph. A season with a null timezone makes
    // every event unplaceable, which is the normal case for this very banner.
    const games = Array.from({ length: 400 }, (_, i) => ({
      id: `game-${i}`,
      game_slots: {
        slot_date: `2026-${String((i % 12) + 1).padStart(2, '0')}-0${(i % 9) + 1}`,
        start_time: `${String(9 + (i % 10)).padStart(2, '0')}:00:00`,
        end_time: `${String(10 + (i % 10)).padStart(2, '0')}:30:00`,
        start: null,
        end: null,
        fields: { name: 'Field', locations: { name: 'Park' } },
      },
    }));
    const events = buildFeedEvents({ teamName: 'Tigers', timezone: null, games });
    const summary = summariseUnplaceable(events);

    expect(summary.count).toBe(400);
    expect(Object.keys(summary.byCode)).toEqual(['SEASON_TIMEZONE_MISSING']);
    // One sentence, not four hundred.
    expect(summary.sentence.split(';')).toHaveLength(1);

    const caldesc = render(events, null)
      .split('\r\n')
      .find((line) => line.startsWith('X-WR-CALDESC:'));
    expect(caldesc.length).toBeLessThan(400);
  });

  it('places the good events and TBDs only the bad one', () => {
    // Per event, never per feed: one unplaceable game must not cost a family
    // the rest of its season.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [
        gameRow({ slot_date: '2026-03-08', start_time: '02:30:00', end_time: '04:00:00' }),
        { ...gameRow(), id: 'game-2' },
      ],
    });
    expect(events.filter((e) => e.kind === 'timed')).toHaveLength(1);
    expect(events.filter((e) => e.kind === 'unplaceable')).toHaveLength(1);
  });
});

describe('ICS Generator (RFC 5545)', () => {
  it('generates strict CRLF line endings and standard ICS wrapping', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow()],
      practices: [practiceRow()],
    });
    const output = render(events, 'America/New_York');

    const newlineMatches = output.match(/\r\n/g);
    const badNewlineMatches = output.match(/[^\r]\n/g);
    expect(newlineMatches).toBeTruthy();
    expect(newlineMatches.length).toBeGreaterThan(10);
    expect(badNewlineMatches).toBeNull();

    expect(output.startsWith('BEGIN:VCALENDAR\r\n')).toBe(true);
    expect(output.endsWith('END:VCALENDAR\r\n')).toBe(true);
    expect(output).toContain('VERSION:2.0');
    expect(output).toContain('CALSCALE:GREGORIAN');
    expect(output).toContain('METHOD:PUBLISH');
    expect(output).toContain('PRODID:-//Test Org//SquadLogic//EN');
    expect(output).toContain('X-WR-CALNAME:Tigers Schedule');
    expect(output).toContain(`DTSTAMP:20250101T120000Z`);
  });

  it('escapes the ICS specials that would otherwise inject a header', () => {
    expect(sanitizeIcsValue('Line1\r\nLine2')).toBe('Line1 Line2');
    expect(sanitizeIcsValue('a,b;c\\d')).toBe('a\\,b\\;c\\\\d');

    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow({ fields: { name: 'Field, 1;A', locations: { name: 'North\nPark' } } })],
    });
    const output = render(events, 'America/New_York');
    expect(output).toContain('LOCATION:North Park\\, Field\\, 1\\;A');
    expect(output.match(/[^\r]\n/g)).toBeNull();
  });
});

describe('the /code-review findings, kept red-able', () => {
  it('a bare `time` in the timestamptz column does not reintroduce the NaN', () => {
    // `placeSlotTime` used to hand its caller whatever `anchorToSeasonClock`
    // passed through, and the caller did `new Date(iso)`. A `game_slots.start`
    // of '16:00:00' is not a naive DATE-TIME, so the anchor leaves it alone,
    // and `new Date('16:00:00')` is Invalid Date — the original LIVE-5 symptom,
    // straight back, through the column the fix added to the select.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow({ start: '16:00:00', end: '17:30:00' })],
    });
    expect(tbd(events[0]).code).toBe('WALL_TIME_UNREADABLE');
    expect(render(events, 'America/New_York')).not.toMatch(/NaN/);
  });

  it('a bare calendar date in that column is refused, not read as UTC midnight', () => {
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow({ start: '2026-11-07', end: '2026-11-08' })],
    });
    expect(events[0].kind).toBe('unplaceable');
    // The control: the old path produced a real-looking instant for this.
    expect(render(events, 'America/New_York')).not.toContain('DTSTART:20261107T000000Z');
  });

  it('names the BLOCKING finding, not merely the first one', () => {
    // A fall-back-night practice whose end time is unreadable produces
    // [WALL_TIME_AMBIGUOUS, WALL_TIME_UNREADABLE]. `findings[0]` reported the
    // ambiguity — a code that never refuses, and one deliberately absent from
    // the cause table, so the VEVENT explained itself with the generic
    // fallback while the real cause was thrown away.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      practices: [
        practiceRow(
          { day_of_week: 'sun', start_time: '01:30:00', end_time: '25:61:00' },
          { effective_date_range: '[2026-11-01,2026-11-02)' }
        ),
      ],
    });
    // The start is ambiguous (placed, informational); the END is unreadable
    // (blocking). `findings[0]` is the ambiguity, which never refuses.
    expect(tbd(events[0]).code).toBe('WALL_TIME_UNREADABLE');
    expect(tbd(events[0]).code).not.toBe('WALL_TIME_AMBIGUOUS');
    const ics = render(events, 'America/New_York').replace(/\r\n /g, '');
    expect(ics).toContain('the scheduled date or time could not be read');
  });

  it('reports an ambiguous hour on a placed event instead of swallowing it', () => {
    // 01:30 on 2026-11-01 in New York happens twice. The event IS placed, at
    // the first occurrence, and the note rides along — in the VEVENT and in
    // the calendar description.
    const events = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      practices: [
        practiceRow(
          { day_of_week: 'sun', start_time: '01:30:00', end_time: '01:45:00' },
          { effective_date_range: '[2026-11-01,2026-11-02)' }
        ),
      ],
    });
    expect(timed(events[0]).dtstart).toBe('20261101T053000Z'); // EDT, the first
    expect(timed(events[0]).notes).toEqual(['WALL_TIME_AMBIGUOUS']);

    // Unfolded: RFC 5545 folds at 75 octets, so a long line is split and a
    // raw `toContain` on the wire format would be asserting the wrapping.
    const ics = render(events, 'America/New_York').replace(/\r\n /g, '');
    expect(ics).toContain('WALL_TIME_AMBIGUOUS');
    expect(ics).toContain('1 placed events needed a note');

    // Control: an unambiguous event carries no note and adds no CALDESC line.
    const clean = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [gameRow()],
    });
    expect(timed(clean[0]).notes).toEqual([]);
    expect(render(clean, 'America/New_York')).not.toContain('X-WR-CALDESC');
  });

  it('reports a practice assignment it cannot expand at all, rather than dropping it', () => {
    const cases = [
      { row: { ...practiceRow(), practice_slots: null }, code: 'PRACTICE_SLOT_MISSING' },
      { row: practiceRow({ day_of_week: 'noneday' }), code: 'PRACTICE_DAY_UNREADABLE' },
      {
        row: practiceRow({}, { effective_date_range: '[2026-11-02,)' }),
        code: 'PRACTICE_RANGE_UNREADABLE',
      },
    ];
    for (const { row, code } of cases) {
      const events = buildFeedEvents({
        teamName: 'Tigers',
        timezone: 'America/New_York',
        practices: [row],
      });
      expect(events).toHaveLength(1);
      expect(tbd(events[0]).code).toBe(code);
    }
    // ...and a game with no slot row, same rule.
    const noSlot = buildFeedEvents({
      teamName: 'Tigers',
      timezone: 'America/New_York',
      games: [{ id: 'g1', game_slots: null }],
    });
    expect(tbd(noSlot[0]).code).toBe('GAME_SLOT_MISSING');
  });

  it('folds every content line at 75 octets, RFC 5545 §3.1', () => {
    // The header claimed strict RFC 5545 and folded nothing. X-WR-CALDESC is
    // by construction the longest line in the file AND the line that explains
    // the failure case, so an unfolded one is lost exactly when it matters.
    const games = Array.from({ length: 40 }, (_, i) => ({ ...gameRow(), id: `g${i}` }));
    const ics = render(buildFeedEvents({ teamName: 'Tigers', timezone: null, games }), null);

    const encoder = new TextEncoder();
    const over = ics
      .split('\r\n')
      .filter((l) => encoder.encode(l).length > 75)
      .map((l) => `${encoder.encode(l).length}: ${l.slice(0, 40)}…`);
    expect(over).toEqual([]);

    // Meta-assertion: something actually needed folding, or the check above is
    // satisfied by a calendar of short lines.
    expect(ics).toContain('\r\n ');
    const caldesc = ics.slice(ics.indexOf('X-WR-CALDESC:'));
    expect(caldesc.slice(0, caldesc.indexOf('\r\n'))).toBeTruthy();
    // Unfolding restores the sentence intact.
    const unfolded = ics.replace(/\r\n /g, '');
    expect(unfolded).toContain('40 of 40 events have no confirmed time');
  });

  it('folds on octets, never mid-character', () => {
    const line = `SUMMARY:${'é'.repeat(80)}`;
    const folded = foldIcsLine(line);
    const encoder = new TextEncoder();
    for (const segment of folded.split('\r\n')) {
      expect(encoder.encode(segment).length).toBeLessThanOrEqual(75);
    }
    expect(folded.replace(/\r\n /g, '')).toBe(line);
    // Control: a short line is returned untouched.
    expect(foldIcsLine('VERSION:2.0')).toBe('VERSION:2.0');
  });

  it('the note summary is bounded by codes, not by events', () => {
    const practices = Array.from({ length: 200 }, (_, i) => ({
      ...practiceRow(
        { day_of_week: 'sun', start_time: '01:30:00', end_time: '01:45:00' },
        { effective_date_range: '[2026-11-01,2026-11-02)' }
      ),
      id: `p${i}`,
    }));
    const notes = summariseNotes(
      buildFeedEvents({ teamName: 'Tigers', timezone: 'America/New_York', practices })
    );
    expect(notes.count).toBe(200);
    expect(notes.sentence.split(';')).toHaveLength(1);
    expect(notes.sentence.length).toBeLessThan(200);
  });
});

/**
 * A failed read is said in the feed, not rendered as an empty calendar (fix #64).
 *
 * Every practices read was failing in production with PGRST201 (an unhinted
 * `practice_slots` embed), and the handler logged it and rendered the games
 * alone -- which a family reads as "no practices". The error contract is the
 * one the feed already uses for events it cannot place: the CALDESC plus the
 * server log, never a 500 that would take the games down with it.
 *
 * The Edge handler (`calendar-feed/index.ts`) imports Deno-only modules and
 * has no Vitest harness. Since 8.6 3b PR 12b its reads live in
 * `_shared/calendar/teamFeed.ts`, which the handler calls with the client
 * injected, so the reads are exercised below against a fake client; the
 * source pins remain for the branches, and the handler's own half is a pin
 * that it hands over to that seam.
 */
describe('calendar feed: a failed read is visible in the feed', () => {
  const HANDLER = fs.readFileSync(
    path.resolve(__dirname, '../supabase/functions/_shared/calendar/teamFeed.ts'),
    'utf8'
  );

  it('renderIcsCalendar says which read failed in the CALDESC', () => {
    const events = buildFeedEvents({
      teamName: 'Test FC',
      timezone: 'America/Los_Angeles',
      games: [gameRow()],
      practices: [],
    });
    const ics = renderIcsCalendar({
      orgName: 'Test Org',
      teamName: 'Test FC',
      timezone: 'America/Los_Angeles',
      events,
      readFailures: ['practices'],
      now: NOW,
    });
    const unfolded = ics.replace(/\r\n /g, '');
    expect(unfolded).toMatch(/X-WR-CALDESC:INCOMPLETE: the practices schedule could not be read/);
    // The games that did load are still in the feed.
    expect(unfolded.match(/BEGIN:VEVENT/g)).toHaveLength(1);
  });

  it('says nothing when every read succeeded', () => {
    const ics = renderIcsCalendar({
      orgName: 'Test Org',
      teamName: 'Test FC',
      timezone: 'America/Los_Angeles',
      events: buildFeedEvents({
        teamName: 'Test FC',
        timezone: 'America/Los_Angeles',
        games: [gameRow()],
      }),
      now: NOW,
    });
    expect(ics).not.toContain('INCOMPLETE');
  });

  it('the handler records a failed practices read and hands it to the renderer', () => {
    const practicesBranch = /if \(practicesError\) \{([\s\S]*?)\n {2}\}/.exec(HANDLER);
    // Meta: the branch was found, so the assertions below read real source.
    expect(practicesBranch, 'practicesError branch').not.toBeNull();
    expect(practicesBranch[1]).toContain("readFailures.push('practices')");

    // The games reads are exercised against the fake client below ("calendar feed reads the saved schedule"): a
    // failed read of either relation is said and logged.
    expect(HANDLER.match(/readFailures\.push\('games'\)/g).length).toBeGreaterThanOrEqual(3);

    const render = /renderIcsCalendar\(\{([\s\S]*?)\}\)/.exec(HANDLER);
    expect(render, 'renderIcsCalendar call').not.toBeNull();
    expect(render[1]).toMatch(/\breadFailures\b/);
  });

  it('the handler embeds practice_slots through practice_slot_id', () => {
    expect(HANDLER).toMatch(/practice_slots!practice_slot_id\s*\(/);
  });

  it('the Edge handler hands the service-role client to composeTeamFeed and renders nothing itself', () => {
    const ENTRY = fs.readFileSync(
      path.resolve(__dirname, '../supabase/functions/calendar-feed/index.ts'),
      'utf8'
    );
    const call = /await composeTeamFeed\(\{([\s\S]*?)\}\);/.exec(ENTRY);
    expect(call, 'composeTeamFeed call').not.toBeNull();
    expect(call[1]).toMatch(/client: supabase as unknown as TeamFeedClient/);
    // The only table the handler reads itself is `team_calendar_tokens` (the
    // token check, 20261021020000), embedding its team.
    expect([...ENTRY.matchAll(/\.from\(\s*'(\w+)'\s*\)/g)].map((m) => m[1])).toEqual([
      'team_calendar_tokens',
    ]);
    // A second build or render path here would be one the seam's tests never run.
    expect(ENTRY).not.toMatch(/\b(buildFeedEvents|renderIcsCalendar)\(/);
  });
});

/**
 * 8.6 3b PR 12b: the Vitest arm of the Deno witnesses in
 * `_shared/tests/ics-feed_test.ts` (plan §6 W4, W11, W13), over the same seed,
 * oracle and fake client (`_shared/tests/feed-exceptions-seed.ts`). Subject
 * sets come from the seeded rows, never from the feed's output.
 */
describe('calendar feed applies saved practice exceptions (8.6 3b PR 12b)', () => {
  const seeded = async (seed = SEED, opts = {}) => {
    const logged = [];
    const result = await composeTeamFeed({
      client: fakeClient(seed, opts),
      team: seed.team,
      orgName: 'Test Org',
      now: NOW,
      log: (message) => logged.push(message),
    });
    return { ...result, logged };
  };

  it("reads the team's own season clock; with none named, the ACTIVE season's, never a newer draft's (Codex, #613; E1)", async () => {
    // The portal reads the team's division's season (PORTAL_TEAM_SELECT); the
    // feed must read the same one. A newer season elsewhere in the organization
    // in another zone, a draft for next year since Phase E1, is what a read for
    // "the newest season" would return.
    const newerSeasons = [
      {
        id: 'season-newer',
        organization_id: SEED.team.organization_id,
        timezone: 'America/Phoenix',
        status: 'draft',
      },
    ];
    const own = await seeded(SEED, { newerSeasons });
    expect(own.ics).toMatch(/X-WR-TIMEZONE:America\/Los_Angeles/);
    // With no season named, the active season's zone is used and the newer
    // draft's is not.
    const unscoped = await seeded(
      { ...SEED, team: { ...SEED.team, season_settings_id: null } },
      { newerSeasons }
    );
    expect(unscoped.ics).toMatch(/X-WR-TIMEZONE:America\/Los_Angeles/);
    expect(unscoped.ics).not.toMatch(/Phoenix/);
    // Control: an organization whose only established season is not active has no clock for an
    // unscoped read (not the draft's), so the assertions above can fail.
    const noActive = await seeded(
      { ...SEED, team: { ...SEED.team, season_settings_id: null } },
      { newerSeasons, seasonStatus: 'completed' }
    );
    expect(noActive.ics).not.toMatch(/X-WR-TIMEZONE:America\/Phoenix/);
    expect(noActive.ics).toMatch(/has no timezone set/);

    const client = fakeClient(SEED, { newerSeasons });
    await composeTeamFeed({
      client,
      team: SEED.team,
      orgName: 'Test Org',
      now: NOW,
      log: () => {},
    });
    const seasonReads = client.calls.filter((c) => c.table === 'season_settings');
    expect(seasonReads).toHaveLength(1);
    expect(seasonReads[0].eq).toEqual([
      ['organization_id', SEED.team.organization_id],
      ['id', 'season-1'],
    ]);
    const unscopedClient = fakeClient(
      { ...SEED, team: { ...SEED.team, season_settings_id: null } },
      { newerSeasons }
    );
    await composeTeamFeed({
      client: unscopedClient,
      team: { ...SEED.team, season_settings_id: null },
      orgName: 'Test Org',
      now: NOW,
      log: () => {},
    });
    const unscopedReads = unscopedClient.calls.filter((c) => c.table === 'season_settings');
    expect(unscopedReads[0].eq).toEqual([
      ['organization_id', SEED.team.organization_id],
      ['status', 'active'],
    ]);
  });

  it('the Edge handler passes the team division season to the feed', () => {
    const ENTRY = fs.readFileSync(
      path.resolve(__dirname, '../supabase/functions/calendar-feed/index.ts'),
      'utf8'
    );
    expect(ENTRY).toMatch(/division:divisions\(season_settings_id\)/);
    expect(ENTRY).toMatch(/season_settings_id: team\.division\?\.season_settings_id \?\? null/);
  });

  it('the seed exercises every case, and the meter goes red with every window moved off', () => {
    const counts = exerciseOf(SEED);
    for (const [name, n] of Object.entries(counts)) expect(n, name).toBeGreaterThanOrEqual(1);
    expect(Object.values(exerciseOf(shiftWindows(SEED, 1100)))).toEqual([0, 0, 0, 0, 0]);
  });

  it('W11: the rendered VEVENT set and CALDESC count are the seed oracle, exactly', async () => {
    const { ics, readFailures } = await seeded();
    expect(readFailures).toEqual([]);
    expect(feedProblems(ics, SEED)).toEqual([]);
    // The oracle is not satisfied by the bare series ("pass exceptions: []").
    const bare = await seeded({ ...SEED, exceptions: [] });
    expect(feedProblems(bare.ics, SEED).length).toBeGreaterThan(0);
  });

  it('W4: a tail TIME TBD gives one dated all-day TENTATIVE VEVENT per weekday of its window', async () => {
    const { ics } = await seeded();
    const tail = SEED.exceptions.find((e) => e.id === 'exc-tail');
    const row = SEED.practices.find((r) => r.id === tail.assignment_id);
    const w = seedRange(tail.window);
    const dates = seedWeekdays(row.practice_slots.day_of_week, w.first, w.last);
    expect(dates.length).toBeGreaterThanOrEqual(4);
    expect(dates.every((d) => d > seedRange(row.effective_date_range).last)).toBe(true);
    const byUid = new Map(parseIcs(ics).vevents.map((v) => [v.uid, v]));
    for (const d of dates) {
      expect(byUid.get(`${row.id}_${d}`), d).toMatchObject({
        allDay: true,
        status: 'TENTATIVE',
        summary: 'TIME TBD - Practice - Test Tigers',
      });
    }
  });

  it('W13: a failed exceptions read says INCOMPLETE and still shows the practices', async () => {
    const { ics, readFailures, logged } = await seeded(SEED, { fail: ['practice_exceptions'] });
    expect(readFailures).toEqual(['practice changes']);
    expect(parseIcs(ics).caldesc).toContain(
      'INCOMPLETE: practice changes could not be read\\, so some practices shown may have moved'
    );
    expect(feedProblems(ics, { ...SEED, exceptions: [] })).toEqual([]);
    expect(logged.some((m) => m.includes('practice_exceptions read failed'))).toBe(true);
  });
});

/**
 * F11-3 task C2 and E2 (docs/changes/2026-11-06-games-table-source-of-truth.md): the feed reads the SAVED schedule.
 * It asks `current_game_runs` for the team's organization and season, then reads the team's `game_assignments` of
 * those runs, and places each game at its own start and end. The Vitest arm of the Deno cases in
 * `_shared/tests/ics-feed_test.ts`, over the same seed and fake client; the expected games are computed from the
 * seed, never from the feed's output.
 */
describe('calendar feed reads the saved schedule (F11-3 C2, E2)', () => {
  const GAMES_SEED = {
    ...SEED,
    practices: [],
    exceptions: [],
    games: SAVED_GAMES,
    currentRuns: CURRENT_RUNS,
  };
  const compose = async (seed = GAMES_SEED, opts = {}) => {
    const logged = [];
    const client = fakeClient(seed, opts);
    const result = await composeTeamFeed({
      client,
      team: seed.team,
      orgName: 'Test Org',
      now: NOW,
      log: (message) => logged.push(message),
    });
    return { ...result, client, logged };
  };
  const gameUids = (events) => events.map((event) => event.uid).sort();

  it('names only this season’s opponents and counts both kinds of unplaced game', async () => {
    const { ics, client } = await compose({ ...GAMES_SEED, ...CALENDAR_GAMES });
    const text = ics.replace(/\r\n /g, '');
    expect(text).toContain('SUMMARY:Game: Test Tigers vs Example Owls');
    expect(text).toContain('DESCRIPTION:Home game against Example Owls');
    expect(text).toContain('DESCRIPTION:Away game against Example Visitors');
    expect(text).toContain('SUMMARY:TIME TBD - Game: Test Tigers vs Example Visitors');
    expect(text).toContain('DTSTART;VALUE=DATE:20261212');
    expect(text).toContain('the imported file gave it no time or no field');
    expect(text).toContain('2 of 4 events have no confirmed time');
    expect(text).not.toContain('UID:shortage-undated');
    const names = client.calls.find((c) => c.table === 'teams');
    expect(names.in).toEqual([['id', ['team-t2', 'team-t3']]]);
    expect(names.eq).toEqual([
      ['organization_id', 'org-o1'],
      ['divisions.organization_id', 'org-o1'],
      ['divisions.season_settings_id', 'season-1'],
    ]);
    expect(names.select).toContain('divisions!inner');
    expect(client.calls.find((c) => c.table === 'game_assignments').select).toContain(
      'home_team_id, away_team_id'
    );
  });

  it('retains games when an opponent disappears and says when unplaced games could not be read', async () => {
    const { ics, readFailures } = await compose(
      {
        ...GAMES_SEED,
        ...CALENDAR_GAMES,
        opponents: [
          { ...CALENDAR_GAMES.opponents[0], organization_id: 'org-o2', name: 'Unrelated team' },
          {
            ...CALENDAR_GAMES.opponents[1],
            divisions: { organization_id: 'org-o1', season_settings_id: 'season-0' },
            name: 'Earlier season',
          },
        ],
      },
      { fail: ['schedule_tbd'] }
    );
    expect(readFailures).toEqual(['unplaced games']);
    expect(ics).toContain('SUMMARY:Game: Test Tigers\r\n');
    expect(ics).not.toContain('undefined');
    expect(ics).not.toContain('Unrelated team');
    expect(ics).not.toContain('Earlier season');
  });

  it('uses the same reason as the master export for every stored game shortage', () => {
    for (const reason of SCHEDULE_TBD_STORED_GAME_REASONS) {
      expect(UNPLACEABLE_CAUSES[reason], reason).toBe(describeScheduleTbdReason('game', reason));
    }
  });

  it('keeps the tail after a shortage page and a second batch of opponent labels', async () => {
    const opponents = Array.from({ length: 101 }, (_, i) => ({
      ...CALENDAR_GAMES.opponents[0],
      id: `opponent-${i}`,
      name: `Example Team ${i}`,
    }));
    const shortages = Array.from({ length: 501 }, (_, i) => ({
      ...CALENDAR_GAMES.shortages[0],
      id: `row-${String(i).padStart(3, '0')}`,
      away_team_id: opponents[i % opponents.length].id,
      game_date: '2026-12-12',
    }));
    const { events, client } = await compose({ ...GAMES_SEED, games: [], shortages, opponents });
    expect(events).toHaveLength(501);
    for (const i of [100, 500]) {
      expect(events.find((event) => event.uid === `shortage-${shortages[i].id}`)).toMatchObject({
        title: `Game: Test Tigers vs ${opponents[i % opponents.length].name}`,
      });
    }
    expect(client.calls.filter((c) => c.table === 'schedule_tbd')).toMatchObject([
      { range: [0, 499], order: 'id' },
      { range: [500, 999], order: 'id' },
    ]);
  });

  it('keeps available game dates if opponent names cannot be read and says which information is incomplete', async () => {
    const { ics, readFailures } = await compose(
      { ...GAMES_SEED, ...CALENDAR_GAMES },
      { fail: ['teams'] }
    );
    expect(readFailures).toEqual(['opponent names']);
    const unfolded = ics.replace(/\r\n /g, '');
    expect(unfolded).toContain('opponent names could not be read for some games');
    expect(unfolded).toContain('DTSTART;VALUE=DATE:20261212');
    expect(unfolded).toContain('SUMMARY:Game: Test Tigers\r\n');
  });

  it('the seed reaches every case: an older run, another team, another organization, a long game', () => {
    expect(savedGameIdsOf(GAMES_SEED).sort()).toEqual(['game-away-long', 'game-home']);
    expect(SAVED_GAMES.length).toBe(5);
  });

  it("shows the team's games of its season's current run and no other", async () => {
    const { events, readFailures, client } = await compose();
    expect(readFailures).toEqual([]);
    expect(gameUids(events)).toEqual(savedGameIdsOf(GAMES_SEED).sort());
    // What was read, and how it was scoped (the service role has no row policy to scope it).
    const tables = client.calls.map((call) => call.table);
    expect(tables).not.toContain('games');
    const runs = client.calls.find((call) => call.table === 'current_game_runs');
    expect(runs.eq).toEqual([
      ['organization_id', 'org-o1'],
      ['season_settings_id', 'season-1'],
    ]);
    const games = client.calls.find((call) => call.table === 'game_assignments');
    expect(games.eq).toEqual([['organization_id', 'org-o1']]);
    expect(games.in).toEqual([['run_id', ['run-current']]]);
    expect(games.or).toEqual(['home_team_id.eq.team-t1,away_team_id.eq.team-t1']);
    expect(games.select).toContain('game_slots!game_slot_id');
  });

  it('E2: a game is placed at its own start and end, not its slot’s', async () => {
    const { ics } = await compose();
    const unfolded = ics.replace(/\r\n /g, '');
    // game-away-long: the slot ends 10:00 local (17:00Z), the game at 17:30Z.
    expect(unfolded).toContain('DTSTART:20261010T160000Z');
    expect(unfolded).toContain('DTEND:20261010T173000Z');
    expect(unfolded).not.toContain('DTEND:20261010T170000Z');
  });

  it('a team with no season named reads every current run of its organization, never another organization’s', async () => {
    const seed = { ...GAMES_SEED, team: { ...GAMES_SEED.team, season_settings_id: null } };
    const { events, client } = await compose(seed);
    expect(gameUids(events)).toEqual(savedGameIdsOf(seed).sort());
    const games = client.calls.find((call) => call.table === 'game_assignments');
    expect(games.in).toEqual([['run_id', ['run-current', 'run-last-season']]]);
  });

  it('a season with no saved schedule reads no game and says nothing is wrong', async () => {
    const { events, readFailures, client } = await compose({ ...GAMES_SEED, currentRuns: [] });
    expect(events).toEqual([]);
    expect(readFailures).toEqual([]);
    expect(client.calls.map((call) => call.table)).not.toContain('game_assignments');
  });

  it.each(['current_game_runs', 'game_assignments'])(
    'a failed read of %s is said in the feed and logged, never swallowed',
    async (table) => {
      const { ics, readFailures, logged, events } = await compose(GAMES_SEED, { fail: [table] });
      expect(readFailures).toEqual(['games']);
      expect(events).toEqual([]);
      expect(ics.replace(/\r\n /g, '')).toMatch(
        /X-WR-CALDESC:INCOMPLETE: the games schedule could not be read/
      );
      expect(logged.some((message) => /games read failed/.test(message))).toBe(true);
    }
  );

  it('a team with no organization cannot be scoped: its games are not read, and that is said', async () => {
    const seed = { ...GAMES_SEED, team: { ...GAMES_SEED.team, organization_id: null } };
    const { readFailures, client } = await compose(seed);
    expect(readFailures).toContain('games');
    expect(client.calls.map((call) => call.table)).not.toContain('game_assignments');
  });
});
