import { describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen } from '@testing-library/react';
import DesktopRegistrationImport from '../frontend/src/components/desktop/DesktopRegistrationImport.jsx';
import { readRegistrationWorkbook } from '../frontend/src/lib/registrationWorkbook.js';
import writeXlsxFile from 'write-excel-file/node';
import { strFromU8, strToU8, unzipSync, zipSync } from 'fflate';

async function workbook() {
  const header = [
    'Role',
    'Registration ID',
    'First Name',
    'Last Name',
    'Date of Birth',
    'Division',
  ].map((value) => ({ type: String, value }));
  const sheet = (role, lastName) => [
    header,
    [
      { type: String, value: role },
      { type: String, value: '0007' },
      { type: String, value: 'River' },
      { type: String, value: lastName },
      { type: Date, value: new Date(Date.UTC(2016, 7, 20)), format: 'mm/dd/yyyy' },
      { type: String, value: 'U10' },
    ],
  ];
  const buffer = await writeXlsxFile([
    { sheet: 'Volunteers', data: sheet('Coach', 'Coach') },
    { sheet: 'Youth', data: sheet('Player', 'Sample') },
  ]).toBuffer();
  return new File([new Uint8Array(buffer)], 'synthetic.xlsx');
}

describe('registration workbooks', () => {
  it('requires an explicit choice for a worksheet using a shared former division label', async () => {
    const client = {
      previewRegistrations: vi.fn().mockResolvedValue({
        created: 1,
        updated: 0,
        unchanged: 0,
        changes: [],
        previewToken: 'reviewed',
      }),
    };
    const snapshot = {
      league: { id: 'league', revision: 3, seasonYear: 2026, ageCutoffMode: 'school_year_aug_jul' },
      divisions: [
        { id: 'a', name: 'Falcons', importAliases: ['U10'], gender_policy: 'boys' },
        { id: 'b', name: 'Eagles', importAliases: ['U10'], gender_policy: 'girls' },
      ],
    };
    render(
      <DesktopRegistrationImport
        client={client}
        snapshot={snapshot}
        profile={{ id: 'profile', name: 'Admin' }}
        onSaved={vi.fn()}
      />
    );
    fireEvent.change(screen.getByLabelText('Registration file'), {
      target: { files: [await workbook()] },
    });
    fireEvent.change(await screen.findByLabelText('Registration worksheet'), {
      target: { value: 'Youth' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Preview worksheet' }));
    const choice = await screen.findByRole('combobox', { name: /U10.*No gender provided/ });
    const next = screen.getByRole('button', { name: 'Preview matched registrations' });
    expect(next).toBeDisabled();
    expect(screen.queryByRole('option', { name: /Use file label/ })).not.toBeInTheDocument();
    expect(client.previewRegistrations).not.toHaveBeenCalled();
    fireEvent.change(choice, { target: { value: 'b' } });
    fireEvent.click(next);
    await screen.findByText('1 new · 0 changed · 0 unchanged');
    expect(
      client.previewRegistrations.mock.calls[0].flat().find((row) => row?.division_name)
    ).toMatchObject({ division_name: 'Eagles' });
  });

  it('keeps the file local, requires a worksheet, refuses the coach rows and previews only selected players', async () => {
    const client = {
      previewRegistrations: vi.fn().mockResolvedValue({
        created: 1,
        updated: 0,
        unchanged: 0,
        changes: [],
        previewToken: 'reviewed',
      }),
    };
    const snapshot = {
      league: { id: 'league', seasonYear: 2026, ageCutoffMode: 'school_year_aug_jul', revision: 3 },
      divisions: [],
    };
    render(
      <DesktopRegistrationImport
        client={client}
        snapshot={snapshot}
        profile={{ id: 'profile', name: 'Admin' }}
        onSaved={vi.fn()}
      />
    );
    fireEvent.change(screen.getByLabelText('Registration file'), {
      target: { files: [await workbook()] },
    });
    const picker = await screen.findByLabelText('Registration worksheet');
    expect(picker).toHaveValue('');
    expect(screen.getByRole('button', { name: 'Preview worksheet' })).toBeDisabled();
    fireEvent.change(picker, { target: { value: 'Volunteers' } });
    fireEvent.click(screen.getByRole('button', { name: 'Preview worksheet' }));
    expect(await screen.findByRole('alert')).toHaveTextContent(/no player rows/i);
    expect(client.previewRegistrations).not.toHaveBeenCalled();
    fireEvent.change(picker, { target: { value: 'Youth' } });
    fireEvent.click(screen.getByRole('button', { name: 'Preview worksheet' }));
    expect(
      await screen.findByRole('heading', { name: 'Review synthetic.xlsx · Youth' })
    ).toBeVisible();
    const rows = client.previewRegistrations.mock.calls[0][2];
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ external_registration_id: '0007', last_name: 'Sample' });
    expect(rows[0]).not.toHaveProperty('date_of_birth');
    fireEvent.click(screen.getByRole('button', { name: 'Cancel import' }));
    expect(screen.queryByRole('button', { name: 'Import players' })).toBeNull();
  });
  it('offers the named worksheets and preserves Excel dates, source IDs and the selected data', async () => {
    const source = await workbook();
    const result = await readRegistrationWorkbook(source);
    expect(result.sheets).toEqual([
      { name: 'Volunteers', rows: 1 },
      { name: 'Youth', rows: 1 },
    ]);
    const data = result.select('Youth');
    expect(data).toContain('0007');
    expect(data).toContain('2016-08-20');
    expect(data).toContain('Player');
    expect(data).not.toContain('Coach');
    expect(() => result.select('Missing')).toThrow(/worksheet/i);
  });

  it('normalizes integer-valued ages while preserving registration digits beyond JS precision', async () => {
    const rows = [
      ['Age', 'Registration ID'].map((value) => ({ type: String, value })),
      [8, 987654].map((value) => ({ type: Number, value })),
    ];
    const ordinary = await writeXlsxFile([{ sheet: 'Youth', data: rows }]).toBuffer();
    const files = unzipSync(new Uint8Array(ordinary));
    const sheet = 'xl/worksheets/sheet1.xml';
    const xml = strFromU8(files[sheet]);
    expect(xml).toContain('<v>8</v>');
    expect(xml).toContain('<v>987654</v>');
    files[sheet] = strToU8(
      xml.replace('<v>8</v>', '<v>8.0</v>').replace('<v>987654</v>', '<v>1234567890123456789</v>')
    );
    const file = new File([new Uint8Array(zipSync(files))], 'numeric.xlsx');
    expect((await readRegistrationWorkbook(file)).select('Youth').split('\r\n')[1]).toBe(
      '8,1234567890123456789'
    );
  });

  it('reports an unreadable workbook and an archive outside the supported size before reading sheets', async () => {
    await expect(
      readRegistrationWorkbook(new File(['not a workbook'], 'bad.xlsx'))
    ).rejects.toThrow(/could not read|invalid|not.*workbook/i);
    const excessive = zipSync({ 'oversized.xml': strToU8('x'.repeat(1024)) });
    const file = new File([new Uint8Array(excessive)], 'over-budget.xlsx');
    await expect(readRegistrationWorkbook(file, { maxInflatedBytes: 512 })).rejects.toThrow(
      /expanded size/i
    );
  });
});
