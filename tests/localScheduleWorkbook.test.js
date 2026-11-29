import { describe, it, expect } from 'vitest';
import writeXlsxFile from 'write-excel-file/node';
import { readRegistrationWorkbook } from '../frontend/src/lib/registrationWorkbook.js';
import {
  flatScheduleRows,
  inspectPracticeGrid,
  practiceGridRows,
  proposeScheduleColumns,
} from '../frontend/src/lib/localScheduleWorkbook.js';

describe('local schedule workbooks', () => {
  it('preserves a selected worksheet’s time of day and keeps registration CSV dates compatible', async () => {
    const dt = new Date(Date.UTC(2026, 8, 8, 16, 45));
    const source = await writeXlsxFile([
      {
        sheet: 'Schedule',
        data: [
          [{ value: 'Start', type: String }],
          [{ value: dt, type: Date, format: 'yyyy-mm-dd hh:mm' }],
        ],
      },
    ]).toBuffer();
    const workbook = await readRegistrationWorkbook(
      new File([new Uint8Array(source)], 'schedule.xlsx')
    );
    expect(workbook.selectCells('Schedule')[1][0].toISOString()).toBe(dt.toISOString());
    expect(workbook.select('Schedule')).toContain('2026-09-08');
    expect(workbook.select('Schedule')).not.toContain('16:45');
    expect(workbook.selectedMerges('Schedule')).toEqual([]);
    expect(() => workbook.selectCells('Other')).toThrow(/worksheet/);
  });
  it('recognizes the game workbook header and converts explicit total durations without reading note columns', () => {
    const cells = [
      [
        'Date',
        'Kickoff',
        'Campus',
        'Field',
        'Game Length w/Half',
        'Format',
        'Division',
        'Home',
        'Away',
        'Notes',
      ],
      [
        '9/12/2026',
        '9:00 AM',
        'Park',
        'West',
        '2 x 25 min + 5 (55 min)',
        'A',
        'U10',
        'North',
        'South',
        'private unused cell',
      ],
    ];
    const result = flatScheduleRows('games', cells, 0, proposeScheduleColumns('games', cells[0]));
    expect(result.rows[0]).toEqual({
      Date: '9/12/2026',
      'Start Time': '9:00 AM',
      Length: '55',
      Venue: 'Park',
      Field: 'West',
      Division: 'U10',
      'Home Team': 'North',
      'Away Team': 'South',
    });
    expect(JSON.stringify(result)).not.toContain('private unused cell');
  });
  it('exports only explicitly timed grid cells, honors merged whole fields and keeps open supply distinct from a hold', () => {
    const grid = inspectPracticeGrid(
      [
        ['Group', 'Monday', '', 'Tuesday', ''],
        ['', null, null, '4:00 PM', '4:45 PM'],
        [],
        ['West A', '', '', 'River', 'Clinic'],
        ['West B', '', '', '', ''],
      ],
      ['D4:D5']
    );
    expect(grid.blocks).toHaveLength(1);
    expect(grid.blocks[0].entries).toHaveLength(3);
    const table = practiceGridRows(grid, {
      grounds: {
        'West A': { location: 'Park', field: 'West', subunit: 'Half A' },
        'West B': { location: 'Park', field: 'West', subunit: 'Half B' },
      },
      holds: ['Clinic'],
    });
    expect(table.rows[0]).toMatchObject({
      Team: 'River',
      Subunit: '',
      Day: 'Tuesday',
      Start: '16:00',
      Length: '45',
    });
    expect(table.rows[1]).toMatchObject({ Team: '', Use: 'hold', Subunit: 'Half A' });
    expect(table.rows[2]).toMatchObject({ Team: '', Use: '', Subunit: 'Half B' });
  });
  it('keeps grounds after blank separator rows and excludes covered activity rectangles', () => {
    const grid = inspectPracticeGrid(
      [
        ['Ground', 'Monday', '', 'Tuesday', ''],
        ['', '16:00', '17:00', '16:00', '17:00'],
        ['One', 'North', '', '', ''],
        [],
        ['.'],
        ['Two', '', '', 'Clinic', ''],
        ['Three', 'South', '', '', ''],
      ],
      ['D6:E7']
    );
    expect(grid.blocks[0].sourceCells).toBe(12);
    expect(grid.grounds).toEqual(['One', 'Two', 'Three']);
    expect(grid.teamLabels).toEqual(['North', 'Clinic', 'South']);
    expect(grid.blocks[0].entries.filter((e) => e.mergedArea)).toHaveLength(1);
    expect(grid.blocks[0].entries).toHaveLength(9);
  });
});
