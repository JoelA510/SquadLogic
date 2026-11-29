import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { parseDryRun, parseMigrationList } from '../ci/migrationGuard.mjs';

/** A new fork destination has no historical ledger to compare with production. */
export function verifyEmptyBootstrap({ catalog, ledger, dryRun, files }) {
  const fields = [
    'public_objects',
    'unexpected_schemas',
    'accounts',
    'storage_buckets',
    'stored_objects',
  ];
  if (catalog?.rows?.length !== 1 || !fields.every((name) => catalog.rows[0]?.[name] === 0)) {
    throw new Error(
      'Use a new unused Supabase project. Its schema, user and Storage inventory must all be verified empty.'
    );
  }
  const listed = parseMigrationList(ledger);
  parseDryRun(dryRun);
  const plan = JSON.parse(dryRun);
  if (
    listed.applied.length ||
    listed.remoteOnly.length ||
    ![plan.roles, plan.seeds].every((items) => Array.isArray(items) && !items.length)
  ) {
    throw new Error(
      'The first-install bootstrap requires a completely empty remote migration ledger and no seed data or role changes.'
    );
  }
  const expected = [...files].sort();
  if (!expected.length || expected.some((file) => !/^\d{14}_[^/]+\.sql$/.test(file))) {
    throw new Error('No valid tracked migration inventory was found.');
  }
  const versions = expected.map((file) => file.slice(0, 14));
  const equal = (left, right) =>
    left.length === right.length && left.every((value, i) => value === right[i]);
  if (
    new Set(versions).size !== versions.length ||
    !equal([...listed.pending].sort(), versions) ||
    !equal([...plan.migrations].sort(), expected)
  ) {
    throw new Error(
      'The migration list and dry run must match every tracked migration file in this release.'
    );
  }
  return expected.length;
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  try {
    const [catalogFile, ledgerFile, dryRunFile] = process.argv.slice(2);
    const tracked = execFileSync('git', ['ls-files', '-z', '--', 'supabase/migrations/*.sql'], {
      encoding: 'utf8',
    });
    const count = verifyEmptyBootstrap({
      catalog: JSON.parse(readFileSync(catalogFile, 'utf8')),
      ledger: readFileSync(ledgerFile, 'utf8'),
      dryRun: readFileSync(dryRunFile, 'utf8'),
      files: tracked
        .split('\0')
        .filter(Boolean)
        .map((name) => name.slice('supabase/migrations/'.length)),
    });
    console.log(`Verified an empty application and all ${count} tracked migrations.`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  }
}
