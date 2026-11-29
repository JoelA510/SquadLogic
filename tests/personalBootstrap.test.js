import { describe, expect, it } from 'vitest';
import { verifyEmptyBootstrap } from '../scripts/desktop/bootstrap-personal-project.mjs';

const files = ['20240101010101_first.sql', '20240202020202_second.sql'];
const listed = files.map((name) => ({ local: name.slice(0, 14), remote: '' }));
const input = {
  catalog: {
    rows: [
      {
        public_objects: 0,
        unexpected_schemas: 0,
        accounts: 0,
        storage_buckets: 0,
        stored_objects: 0,
      },
    ],
  },
  ledger: JSON.stringify({ migrations: listed }),
  dryRun: JSON.stringify({
    dryRun: true,
    upToDate: false,
    migrations: files,
    seeds: [],
    roles: [],
  }),
  files,
};

describe('new personal project bootstrap', () => {
  it('accepts only the completely verified empty project and all tracked release files', () => {
    expect(verifyEmptyBootstrap(input)).toBe(2);
  });
  it.each(['roles', 'seeds'])('requires an explicitly empty %s list', (field) => {
    for (const value of [undefined, {}, ['custom']]) {
      expect(() =>
        verifyEmptyBootstrap({
          ...input,
          dryRun: JSON.stringify({ ...JSON.parse(input.dryRun), [field]: value }),
        })
      ).toThrow('no seed data or role changes');
    }
  });
  it.each(Object.keys(input.catalog.rows[0]))(
    'refuses missing and nonzero %s inventory',
    (name) => {
      for (const value of [undefined, 1]) {
        expect(() =>
          verifyEmptyBootstrap({
            ...input,
            catalog: { rows: [{ ...input.catalog.rows[0], [name]: value }] },
          })
        ).toThrow('unused');
      }
    }
  );
  it('refuses a partial existing ledger and a different same-version filename', () => {
    expect(() =>
      verifyEmptyBootstrap({
        ...input,
        ledger: JSON.stringify({
          migrations: [{ ...listed[0], remote: listed[0].local }, listed[1]],
        }),
      })
    ).toThrow('empty remote');
    expect(() =>
      verifyEmptyBootstrap({
        ...input,
        dryRun: JSON.stringify({
          dryRun: true,
          upToDate: false,
          migrations: [files[0], '20240202020202_different.sql'],
          roles: [],
          seeds: [],
        }),
      })
    ).toThrow('every tracked');
  });
  it('refuses seeds, an incomplete inventory and duplicate versions', () => {
    expect(() =>
      verifyEmptyBootstrap({
        ...input,
        dryRun: JSON.stringify({
          dryRun: true,
          upToDate: false,
          migrations: files,
          seeds: ['seed.sql'],
        }),
      })
    ).toThrow('seed');
    expect(() => verifyEmptyBootstrap({ ...input, files: [files[0]] })).toThrow('every tracked');
    expect(() => verifyEmptyBootstrap({ ...input, files: [files[0], files[0]] })).toThrow(
      'every tracked'
    );
  });
});
