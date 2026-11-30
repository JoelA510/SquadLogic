/**
 * Steps for the real-backend project (plan item M4.1): the app's real Supabase
 * client against a local stack (`supabase start`, seeded by
 * tests/e2e/real-backend/seed.sql), with the Edge Functions that stack serves.
 *
 * Every assertion reads the page, or, where the app has no screen for it (the
 * exports bucket's listing, the audit log), the seeded administrator's own
 * session through the stack's APIs, under the same RLS and Storage policies
 * (`adminSession`). Nothing here touches sessionStorage, the mock's
 * `__MOCK_DB__`, or the database directly: what the scenarios prove is that
 * the app, through its own client, RPCs and Edge Functions, does what it
 * shows.
 */
import { createBdd } from 'playwright-bdd';
import { verifyReviewTransfer } from './reviewTransfer.js';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { expect, type Page, type Request } from '@playwright/test';
import {
  SEEDED_ADMIN,
  SENSITIVE_MARKER,
  registrationCsv,
  registrationRecords,
  registrations,
  type ExportShape,
} from './registrations.js';

const { Given, When, Then, Before, After } = createBdd();

Then('a second league can reopen the original generated practice report', async ({ page }) => {
  await verifyReviewTransfer(
    stackUrl(),
    await adminSession(page),
    SEEDED_ADMIN.organizationId,
    true
  );
});

Then(
  'a second league can reopen the generated and manually edited roster reviews',
  async ({ page }) => {
    await verifyReviewTransfer(stackUrl(), await adminSession(page), SEEDED_ADMIN.organizationId);
  }
);

Then('Reports shows the {int} registered players', async ({ page }, count: number) => {
  await page.getByRole('link', { name: 'Reports', exact: true }).click();
  const total = page.getByRole('group', { name: 'Total Players' });
  await expect(total).toContainText(String(count));
  await expect(page.getByRole('alert')).toHaveCount(0);
});

When('I reload Teams before generating', async ({ page }) => {
  await page.goto('/teams');
  await page.reload();
  await expect(page.getByRole('table', { name: 'Division Overview' })).toContainText('24');
});

/** Long enough for the edge runtime's first, cold, request to a function. */
const BACKEND_TIMEOUT = 120_000;

// What the browser saw go wrong, printed when a scenario fails: CI keeps the
// trace as an artifact, but the job log should already say why.
const diagnostics = new WeakMap<Page, string[]>();

Before(async ({ page }) => {
  const lines: string[] = [];
  diagnostics.set(page, lines);
  page.on('console', (message) => {
    if (message.type() === 'error') lines.push(`console.error: ${message.text()}`);
  });
  page.on('pageerror', (error) => lines.push(`pageerror: ${error.message}`));
  // What the app itself sends to import-validation, so a scenario can check
  // the browser's own filter apart from the Edge Function's.
  page.on('request', (request) => {
    if (request.method() === 'POST' && request.url().includes('/functions/v1/import-validation')) {
      stateOf(page).validationBodies = [
        ...(stateOf(page).validationBodies ?? []),
        request.postData() ?? '',
      ];
    }
  });
  page.on('response', (response) => {
    if (response.status() >= 400) {
      lines.push(`HTTP ${response.status()} ${response.request().method()} ${response.url()}`);
    }
  });
});

After(async ({ page, $testInfo }) => {
  if ($testInfo.status === $testInfo.expectedStatus) return;
  const body = await page
    .locator('body')
    .innerText({ timeout: 5_000 })
    .catch((error: Error) => `(could not read the page: ${error.message})`);
  console.log(
    [
      `--- real-backend diagnostics: ${$testInfo.title}`,
      `url: ${page.url()}`,
      ...(diagnostics.get(page) ?? []).slice(-40),
      '--- page text (first 4000 characters)',
      body.slice(0, 4000),
      '---',
    ].join('\n')
  );
});

Given('I am signed in as the seeded administrator', async ({ page }) => {
  await page.goto('/');
  await page.locator('#email').fill(SEEDED_ADMIN.email);
  await page.locator('#password').fill(SEEDED_ADMIN.password);
  await page.locator('button[type="submit"]').click();
  // The login form goes, and the dashboard shell (its navigation) comes.
  await expect(page.locator('#password')).toHaveCount(0, { timeout: 30_000 });
  await expect(page.getByRole('navigation').first()).toBeVisible({ timeout: 30_000 });
});

When('I import the {string} registration export', async ({ page }, shape: string) => {
  if (shape !== 'full' && shape !== 'narrow' && shape !== 'sensitive') {
    throw new Error(`unknown export shape: ${shape}`);
  }
  await page.goto('/import');
  await expect(page.getByRole('heading', { name: 'Data Import' })).toBeVisible({ timeout: 30_000 });
  // A completed import is remembered across reloads; start a new one. Wait
  // for the panel to settle on one state or the other before choosing. No
  // retry: a reset panel that is put back to "Import Applied" is the defect
  // PR #578 fixed in ImportContext, and this step must fail on it.
  const fileInput = page.locator('input[type="file"]');
  const another = page.getByRole('button', { name: 'Upload Another File' });
  await expect(fileInput.or(another).first()).toBeAttached({ timeout: 30_000 });
  if (await another.isVisible()) {
    await another.click();
    await expect(fileInput).toBeAttached();
  }
  // The import audit rows already on file, so the Then step can tell this
  // import's rows from the ones earlier imports wrote.
  stateOf(page).auditBefore = new Set((await importAuditRows(page)).map((row) => row.id));
  await fileInput.setInputFiles({
    name: `registrations-${shape}.csv`,
    mimeType: 'text/csv',
    buffer: Buffer.from(registrationCsv(shape as ExportShape)),
  });
  await page.getByRole('button', { name: 'Start Import' }).click({ timeout: 30_000 });

  const applied = page.getByRole('heading', { name: /^Import Applied/ });
  const failed = page.getByTestId('import-error-banner');
  await expect(applied.or(failed)).toBeVisible({ timeout: BACKEND_TIMEOUT });
  await expect(failed).toHaveCount(0);
});

Then(
  'the import log reports {int} players inserted and {int} updated',
  async ({ page }, inserted: number, updated: number) => {
    await expect(page.getByTestId('import-log')).toContainText(
      `Roster database updated: ${inserted} inserted, ${updated} updated.`
    );
  }
);

Then('no player row stores a guardian the full export named', async ({ page }) => {
  // Every column of every player row, read as the administrator: a stored
  // guardian is found by its name or email wherever it landed (a column,
  // contact_info, guardian_contacts, custom attributes).
  const { token, anonKey } = await adminSession(page);
  const response = await page.request.get(
    `${stackUrl()}/rest/v1/players?select=*&organization_id=eq.${SEEDED_ADMIN.organizationId}`,
    { headers: { apikey: anonKey, Authorization: `Bearer ${token}` }, timeout: BACKEND_TIMEOUT }
  );
  const rows = (await response.json()) as unknown[];
  expect(response.status(), JSON.stringify(rows).slice(0, 2000)).toBe(200);
  // Not vacuous: both imports wrote these players.
  expect(rows.length, 'player rows read').toBeGreaterThanOrEqual(registrations().length);
  const text = JSON.stringify(rows).toLowerCase();
  for (const player of registrations()) {
    expect(text, `stored guardian email of ${player.lastName}`).not.toContain(
      player.guardianEmail.toLowerCase()
    );
    expect(text, `stored guardian name of ${player.lastName}`).not.toContain(
      player.guardianName.toLowerCase()
    );
  }
});

Then('the app sent import-validation no sensitive column', async ({ page }) => {
  // The browser's own filter, apart from the Edge Function's: what left the
  // page. Not vacuous: the import above made at least one call.
  const bodies = stateOf(page).validationBodies ?? [];
  expect(bodies.length, 'import-validation calls the app made').toBeGreaterThan(0);
  expect(bodies.filter((body) => body.includes(SENSITIVE_MARKER))).toEqual([]);
});

When(
  'I send the sensitive registration export straight to import-validation and apply it',
  async ({ page }) => {
    // The browser strips sensitive columns before upload; this is the call a
    // client that skips the browser makes, as the administrator, so only the
    // Edge Function stands between those columns and the database.
    const { token, anonKey } = await adminSession(page);
    const auth = { apikey: anonKey, Authorization: `Bearer ${token}` };
    const job = await page.request.post(`${stackUrl()}/rest/v1/rpc/create_import_job`, {
      headers: auth,
      data: {
        p_organization_id: SEEDED_ADMIN.organizationId,
        p_import_type: 'players',
        p_file_name: 'registrations-sensitive-direct.csv',
      },
      timeout: BACKEND_TIMEOUT,
    });
    const jobBody = (await job.json()) as { id?: string };
    expect(job.status(), JSON.stringify(jobBody)).toBe(200);
    expect(jobBody.id, 'create_import_job returned the job').toBeTruthy();

    const { records } = registrationRecords('sensitive');
    const validated = await page.request.post(`${stackUrl()}/functions/v1/import-validation`, {
      headers: auth,
      data: {
        import_type: 'players',
        organization_id: SEEDED_ADMIN.organizationId,
        rows: records,
        import_job_id: jobBody.id,
        row_offset: 0,
      },
      timeout: BACKEND_TIMEOUT,
    });
    const validatedBody = (await validated.json()) as {
      staged_rows?: number;
      validated_data?: unknown[];
    };
    expect(validated.status(), JSON.stringify(validatedBody).slice(0, 2000)).toBe(200);
    expect(validatedBody.staged_rows).toBe(records.length);
    // What the function answers is checked too: it echoes the rows it kept.
    expect(JSON.stringify(validatedBody.validated_data)).not.toContain(SENSITIVE_MARKER);

    // A coach row on the same job, staged in staging_import_rows: coaches are
    // the other people import the function strips.
    const coach = await page.request.post(`${stackUrl()}/functions/v1/import-validation`, {
      headers: auth,
      data: {
        import_type: 'coaches',
        organization_id: SEEDED_ADMIN.organizationId,
        rows: [
          {
            'Full Name': 'Coach Sensitive-Direct',
            Email: 'coach.sensitive-direct@example.test',
            'Emergency Contact Phone': SENSITIVE_MARKER,
            medical_info: SENSITIVE_MARKER,
          },
        ],
        import_job_id: jobBody.id,
        row_offset: records.length,
      },
      timeout: BACKEND_TIMEOUT,
    });
    const coachBody = (await coach.json()) as { staged_rows?: number };
    expect(coach.status(), JSON.stringify(coachBody)).toBe(200);
    expect(coachBody.staged_rows).toBe(1);
    const staged = await page.request.get(
      `${stackUrl()}/rest/v1/staging_import_rows?select=*&import_job_id=eq.${jobBody.id}`,
      { headers: auth, timeout: BACKEND_TIMEOUT }
    );
    const stagedRows = (await staged.json()) as unknown[];
    expect(staged.status(), JSON.stringify(stagedRows).slice(0, 2000)).toBe(200);
    expect(stagedRows).toHaveLength(1);
    expect(JSON.stringify(stagedRows)).not.toContain(SENSITIVE_MARKER);

    const finalized = await page.request.post(`${stackUrl()}/rest/v1/rpc/finalize_import_job`, {
      headers: auth,
      data: { p_import_job_id: jobBody.id, p_validation_errors: [] },
      timeout: BACKEND_TIMEOUT,
    });
    const finalizedBody = (await finalized.json()) as { promoted_rows?: number };
    expect(finalized.status(), JSON.stringify(finalizedBody)).toBe(200);
    expect(finalizedBody.promoted_rows).toBe(records.length);
  }
);

Then('no player or staged import row stores a sensitive column', async ({ page }) => {
  // Every column of every row, read as the administrator; a stored sensitive
  // cell is found by its value wherever it landed (a column, custom
  // attributes, a raw or normalized staged payload).
  const { token, anonKey } = await adminSession(page);
  const org = `eq.${SEEDED_ADMIN.organizationId}`;
  for (const table of ['players', 'staging_players']) {
    const response = await page.request.get(
      `${stackUrl()}/rest/v1/${table}?select=*&organization_id=${org}`,
      { headers: { apikey: anonKey, Authorization: `Bearer ${token}` }, timeout: BACKEND_TIMEOUT }
    );
    const rows = (await response.json()) as unknown[];
    expect(response.status(), JSON.stringify(rows).slice(0, 2000)).toBe(200);
    // Not vacuous: the imports above wrote rows here.
    expect(rows.length, `${table} rows read`).toBeGreaterThanOrEqual(registrations().length);
    const stored = rows.filter((row) => JSON.stringify(row).includes(SENSITIVE_MARKER));
    expect(stored, `${table} rows carrying a sensitive column`).toEqual([]);
  }
});

/**
 * The audit actions a player import writes, each as the caller:
 * import-validation's (`recordAuditNow`, made with the caller's client since
 * #577; with the service-role client every one was refused on
 * `audit_log.user_id NOT NULL`, and only logged), and finalize_import_job's.
 * `create_import_job` also writes an `import.started` row, with no row counts
 * (the counts are how the Edge's row is told apart) and, since 20261018050000,
 * no file name: the audit log keeps none (owner decision 2026-10-14).
 */
const IMPORT_AUDIT = { validated: 'import.started', applied: 'import.completed' } as const;

type AuditRow = {
  id: string;
  action: string;
  resource_type: string | null;
  resource_id: string | null;
  user_id: string | null;
  organization_id: string;
  metadata: Record<string, unknown> | null;
};

/** The organization's import audit rows, read as the administrator (RLS: admins read the audit log). */
async function importAuditRows(page: Page): Promise<AuditRow[]> {
  const { token, anonKey } = await adminSession(page);
  const query = new URLSearchParams({
    select: 'id,action,resource_type,resource_id,user_id,organization_id,metadata',
    organization_id: `eq.${SEEDED_ADMIN.organizationId}`,
    action: `in.(${Object.values(IMPORT_AUDIT).join(',')})`,
  });
  const response = await page.request.get(`${stackUrl()}/rest/v1/audit_log?${query}`, {
    headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
    timeout: BACKEND_TIMEOUT,
  });
  const body = (await response.json()) as AuditRow[];
  expect(response.status(), JSON.stringify(body)).toBe(200);
  return body;
}

Then('the audit log records the import as the administrator', async ({ page }) => {
  const before = stateOf(page).auditBefore;
  expect(before, 'the import step read the audit log before it started').toBeDefined();
  const fresh = (await importAuditRows(page)).filter((row) => !before?.has(row.id));
  const seen = JSON.stringify(fresh);
  const total = registrations().length;

  // import-validation's row: one, attributed to the administrator, counting
  // every row of the export as valid.
  const validated = fresh.filter(
    (row) => row.action === IMPORT_AUDIT.validated && row.metadata?.total_rows !== undefined
  );
  expect(
    validated.map((row) => ({
      resource_type: row.resource_type,
      user_id: row.user_id,
      import_type: row.metadata?.import_type,
      total_rows: row.metadata?.total_rows,
      valid_rows: row.metadata?.valid_rows,
      error_rows: row.metadata?.error_rows,
    })),
    `import-validation's ${IMPORT_AUDIT.validated} row, among this import's audit rows: ${seen}`
  ).toEqual([
    {
      resource_type: 'import_job',
      user_id: SEEDED_ADMIN.userId,
      import_type: 'players',
      total_rows: total,
      valid_rows: total,
      error_rows: 0,
    },
  ]);

  // finalize_import_job's rows, for the job it applied: its own, counting the
  // players it wrote, and one per later stage (`metadata.stage`, e.g. the
  // buddy pairs). Every one attributed to the administrator, for one job.
  const applied = fresh.filter((row) => row.action === IMPORT_AUDIT.applied);
  const finalized = applied.filter((row) => row.metadata?.stage === undefined);
  expect(
    finalized.map((row) => ({
      resource_type: row.resource_type,
      user_id: row.user_id,
      status: row.metadata?.status,
      promoted_rows: row.metadata?.promoted_rows,
    })),
    `finalize_import_job's ${IMPORT_AUDIT.applied} row, among: ${seen}`
  ).toEqual([
    {
      resource_type: 'import_job',
      user_id: SEEDED_ADMIN.userId,
      status: 'completed',
      promoted_rows: total,
    },
  ]);
  const job = finalized[0].resource_id;
  expect(job, 'the applied job').toBeTruthy();

  // No import audit row stores the file name: every fresh one, not only the
  // rows picked out below.
  expect(
    fresh.filter((row) => row.metadata !== null && 'file_name' in row.metadata),
    `import audit rows carrying a file name, among: ${seen}`
  ).toEqual([]);
  // create_import_job's row: one, for the applied job, naming the import.
  const started = fresh.filter(
    (row) => row.action === IMPORT_AUDIT.validated && row.metadata?.total_rows === undefined
  );
  expect(
    started.map((row) => ({
      resource_type: row.resource_type,
      resource_id: row.resource_id,
      user_id: row.user_id,
      metadata: row.metadata,
    })),
    `create_import_job's ${IMPORT_AUDIT.validated} row, among: ${seen}`
  ).toEqual([
    {
      resource_type: 'import_job',
      resource_id: job,
      user_id: SEEDED_ADMIN.userId,
      metadata: { import_type: 'players', job_type: 'registration', status: 'importing' },
    },
  ]);
  for (const row of applied) {
    expect([row.user_id, row.resource_id], `every ${IMPORT_AUDIT.applied} row: ${seen}`).toEqual([
      SEEDED_ADMIN.userId,
      job,
    ]);
  }
  stateOf(page).auditBefore = undefined;
});

/** What a scenario learned from one page and checks on a later one. */
const scenarioState = new WeakMap<
  Page,
  {
    teams?: number;
    teamNames?: string[];
    rename?: { id: string; previous: string; renamed: string };
    auditBefore?: Set<string>;
    validationBodies?: string[];
  }
>();
const stateOf = (page: Page) => {
  const state = scenarioState.get(page) ?? {};
  scenarioState.set(page, state);
  return state;
};

When('I generate teams from the import and sync them to Supabase', async ({ page }) => {
  // In-app navigation, as an administrator moves on: the teams page builds
  // its programs from the import this session just applied.
  await page
    .getByRole('navigation')
    .getByRole('link', { name: /Teams & Rosters/ })
    .click();
  const generate = page.getByRole('button', { name: /Generate Teams/ });
  await expect(generate).toBeEnabled({ timeout: 30_000 });
  await generate.click();
  await expect(page.getByText(/Team review staged: \d+ teams?\./)).toBeVisible({
    timeout: 30_000,
  });

  // The sync is read from the team-persistence response, and the next step
  // proves it on a reload. The page's own success line survives the sync too
  // (Wave 3: it used to fall back to its generate view until a reload).
  const [response] = await Promise.all([
    page.waitForResponse(
      (r) => r.url().includes('/functions/v1/team-persistence') && r.request().method() === 'POST',
      { timeout: BACKEND_TIMEOUT }
    ),
    page.getByRole('button', { name: 'Sync to Supabase' }).click(),
  ]);
  const body = (await response.json()) as {
    status?: string;
    message?: string;
    updatedTeams?: number;
    updatedPlayers?: number;
    runId?: string;
  };
  expect(response.status(), body.message).toBe(200);
  expect(body.status, body.message).toBe('success');
  expect(body.updatedPlayers, 'every imported player is placed on a team').toBe(
    registrations().length
  );
  expect(body.updatedTeams).toBeGreaterThan(1);
  await expect(
    page.getByText(
      `Team review applied. ${body.updatedTeams} teams and ${body.updatedPlayers} players synced to Supabase.`
    )
  ).toBeVisible({ timeout: 30_000 });
  stateOf(page).teams = body.updatedTeams;

  // The save wrote its audit row in its own transaction (20261018070000,
  // docs/PLAN_AUDIT_IN_TRANSACTION.md): exactly one `team.saved` row on the
  // run it returned, attributed to the administrator, read with their session.
  expect(body.runId, 'the sync returned its run id').toBeTruthy();
  const { token, anonKey } = await adminSession(page);
  const query = new URLSearchParams({
    select: 'action,resource_type,resource_id,user_id,metadata',
    organization_id: `eq.${SEEDED_ADMIN.organizationId}`,
    action: 'eq.team.saved',
    resource_id: `eq.${body.runId}`,
  });
  const audit = await page.request.get(`${stackUrl()}/rest/v1/audit_log?${query}`, {
    headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
    timeout: BACKEND_TIMEOUT,
  });
  const rows = (await audit.json()) as Array<{
    resource_type: string | null;
    user_id: string | null;
    metadata: Record<string, unknown> | null;
  }>;
  expect(audit.status(), JSON.stringify(rows)).toBe(200);
  expect(
    rows.map((row) => ({
      resource_type: row.resource_type,
      user_id: row.user_id,
      team_count: row.metadata?.team_count,
      team_player_count: row.metadata?.team_player_count,
    })),
    `the team.saved row for run ${body.runId}`
  ).toEqual([
    {
      resource_type: 'scheduler_run',
      user_id: SEEDED_ADMIN.userId,
      team_count: body.updatedTeams,
      team_player_count: body.updatedPlayers,
    },
  ]);
});

Then(
  'reopening a roster whose sync reply was lost acknowledges the saved run once',
  async ({ page }) => {
    await page.goto('/workflow');
    await page.getByRole('button', { name: '2. Teaming & Analysis' }).click();
    page.once('dialog', (dialog) => dialog.accept());
    await page.getByRole('button', { name: 'Re-run Teaming', exact: true }).click();
    await expect(page.getByText(/Team review staged: \d+ teams?/)).toBeVisible();
    // This never-submitted review must survive a reload and still be eligible for its first save.
    await page.reload();
    const sync = page.getByRole('button', { name: 'Sync to Supabase', exact: true });
    await expect(sync).toBeEnabled();

    let reportCommit!: (id: string) => void;
    let reportFailure!: (error: unknown) => void;
    const committed = new Promise<string>((resolve, reject) => {
      reportCommit = resolve;
      reportFailure = reject;
    });
    let releaseReply!: () => void;
    const released = new Promise<void>((resolve) => {
      releaseReply = resolve;
    });
    const endpoint = '**/functions/v1/team-persistence';
    let submissions = 0;
    await page.route(endpoint, async (route) => {
      try {
        submissions += 1;
        const response = await route.fetch();
        const body = await response.json();
        expect(response.status()).toBe(200);
        expect(body.status).toBe('success');
        expect(body.runId).toEqual(expect.any(String));
        reportCommit(body.runId);
        await released;
      } catch (err) {
        reportFailure(err);
      } finally {
        // Best effort: navigation may already have cancelled the held browser request.
        await route.abort().catch(() => {});
      }
    });
    try {
      const [runId] = await Promise.all([committed, sync.click()]);
      const receipt = (url: URL) =>
        url.pathname.endsWith('/rest/v1/scheduler_runs') &&
        url.searchParams.get('id') === 'eq.' + runId;
      await page.route(receipt, (route) =>
        route.fulfill({
          status: 403,
          contentType: 'application/json',
          body: JSON.stringify({ message: 'Receipt read refused in this check.' }),
        })
      );
      await page.reload();
      releaseReply();
      const retry = page.getByRole('button', { name: 'Check saved status again' });
      await expect(retry).toBeVisible();
      await expect(page.getByText(/ready for Supabase sync/)).toHaveCount(0);
      await expect(sync).toHaveCount(0);
      await page.unroute(receipt);
      await retry.click();
      await expect(
        page.getByText('This team review was already saved.', { exact: true })
      ).toBeVisible();
      await expect(page.getByRole('heading', { name: 'Team Review Pending' })).toHaveCount(0);
      await expect(sync).toHaveCount(0);
      await expect(page.getByRole('definition').filter({ hasText: runId })).toHaveText(runId);
      expect(submissions).toBe(1);
      const { token, anonKey } = await adminSession(page);
      const audit = await page.request.get(`${stackUrl()}/rest/v1/audit_log`, {
        params: {
          select: 'resource_id',
          organization_id: 'eq.' + SEEDED_ADMIN.organizationId,
          action: 'eq.team.saved',
          resource_id: 'eq.' + runId,
        },
        headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
      });
      expect(audit.status()).toBe(200);
      expect(await audit.json()).toEqual([{ resource_id: runId }]);
    } finally {
      releaseReply();
      await page.unroute(endpoint);
    }
  }
);

Then('the teams page lists the synced teams after a reload', async ({ page }) => {
  const teams = stateOf(page).teams;
  expect(teams, 'a previous step synced the teams').toBeGreaterThan(0);
  await page.goto('/teams');
  const list = page.getByRole('region', { name: 'Generated Teams' });
  await expect(list).toBeVisible({ timeout: 30_000 });
  // A rename control is offered only for a team with a persisted (uuid) id.
  const renames = list.getByRole('button', { name: /^Rename team / });
  await expect(renames).toHaveCount(teams ?? -1);
  const labels = await renames.evaluateAll((buttons) =>
    buttons.map((b) => b.getAttribute('aria-label') ?? '')
  );
  stateOf(page).teamNames = labels.map((label) => label.replace(/^Rename team /, ''));
});

async function moveReviewedPlayer(page: Page) {
  await page.getByRole('button', { name: 'Edit Mode', exact: true }).click();
  const move = page.getByRole('button', { name: /^Move .+ to another team$/ }).first();
  const playerId = await move.getAttribute('data-roster-move');
  expect(playerId).toBeTruthy();
  await move.press('Enter');
  const dialog = page.getByRole('dialog');
  const destination = dialog.getByLabel('Destination team');
  const teamId =
    (await destination
      .locator('option:enabled[value]:not([value=""])')
      .first()
      .getAttribute('value')) ?? '';
  expect(teamId).toBeTruthy();
  await destination.selectOption(teamId);
  await dialog.getByRole('button', { name: 'Move player' }).click();
  const moved = page.getByTestId('team-column-' + teamId).getByTestId('player-card-' + playerId);
  await expect(moved).toBeVisible();
  return { moved, teamId, playerId };
}

function savedTeamNames(url: URL) {
  return (
    url.pathname.endsWith('/rest/v1/teams') &&
    url.searchParams.get('select') === 'id,name,division_id,is_external'
  );
}

Then('a failed manual roster save keeps the reviewed player move', async ({ page }) => {
  await page.goto('/workflow');
  await page.getByRole('button', { name: '2. Teaming & Analysis' }).click();
  page.once('dialog', (dialog) => dialog.accept());
  await page.getByRole('button', { name: 'Re-run Teaming', exact: true }).click();
  await expect(page.getByText(/Team review staged: \d+ teams?/)).toBeVisible();
  const { moved } = await moveReviewedPlayer(page);
  let release!: () => void;
  const held = new Promise<void>((resolve) => {
    release = resolve;
  });
  await page.route(savedTeamNames, async (route) => {
    await held;
    await route.fulfill({
      status: 403,
      contentType: 'application/json',
      body: JSON.stringify({ message: 'Directory check refused.' }),
    });
  });
  try {
    await page.getByRole('button', { name: 'Save Changes' }).click();
    const renderedMove = moved.locator('[data-roster-move]');
    await renderedMove.focus();
    await expect(renderedMove).not.toBeFocused();
    await expect(renderedMove.click({ trial: true, timeout: 500 })).rejects.toMatchObject({
      name: 'TimeoutError',
    });
    await expect(page.getByText('Saving roster changes…')).toBeVisible();
    release();
    await expect(page.getByText(/Could not check the saved team names/)).toBeVisible();
    await expect(moved.getByRole('button', { name: /^Move .+ to another team$/ })).toBeEnabled();
    await expect(page.getByRole('button', { name: 'Save Changes' })).toBeEnabled();
    await page.getByRole('button', { name: 'Discard Review' }).click();
    await expect(page.getByText('Team review discarded.')).toBeVisible();
  } finally {
    release();
    await page.unroute(savedTeamNames);
  }
});

Then(
  'an unanswered roster name check preserves the player move for one retry',
  async ({ page }) => {
    await page.goto('/teams');
    await expect(page.getByRole('button', { name: 'Edit Mode', exact: true })).toBeVisible();
    await expect(page.getByRole('heading', { name: 'Team Review Pending' })).toHaveCount(0);
    const { moved, playerId, teamId } = await moveReviewedPlayer(page);
    const save = page.getByRole('button', { name: 'Save Changes', exact: true });
    const isWrite = (req: Request) =>
      req.method() === 'POST' &&
      new URL(req.url()).pathname.endsWith('/functions/v1/team-persistence');
    const writes: Request[] = [];
    const countWrite = (req: Request) => {
      if (isWrite(req)) writes.push(req);
    };
    let release!: () => void;
    const held = new Promise<void>((resolve) => {
      release = resolve;
    });
    await page.route(savedTeamNames, async (route) => {
      await held;
      await route.continue();
    });
    page.on('request', countWrite);
    try {
      await page.clock.install();
      await Promise.all([
        page.waitForRequest((req) => savedTeamNames(new URL(req.url()))),
        save.click(),
      ]);
      await page.clock.fastForward(30_001);
      await expect(page.getByText(/Saved team names timed out/)).toBeVisible();
      await expect(moved.getByRole('button', { name: /^Move .+ to another team$/ })).toBeEnabled();
      const late = page.waitForResponse((response) => savedTeamNames(new URL(response.url())));
      release();
      const result = await late;
      expect(result.ok()).toBe(true);
      await result.finished();
      await expect(save).toBeEnabled();
      expect(writes).toHaveLength(0);
      await page.unroute(savedTeamNames);
      const [saved] = await Promise.all([
        page.waitForResponse((r) => isWrite(r.request())),
        save.click(),
      ]);
      expect(saved.ok()).toBe(true);
      expect((await saved.json()).status).toBe('success');
      await expect(page.getByRole('button', { name: 'Edit Mode', exact: true })).toBeVisible();
      await expect(
        page.getByRole('status').filter({ hasText: 'Roster changes synced to Supabase.' })
      ).toBeVisible();
      expect(writes).toHaveLength(1);
      const { token, anonKey } = await adminSession(page);
      const membership = await page.request.get(`${stackUrl()}/rest/v1/team_players`, {
        params: {
          select: 'team_id',
          organization_id: 'eq.' + SEEDED_ADMIN.organizationId,
          player_id: 'eq.' + playerId,
        },
        headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
      });
      expect(membership.ok()).toBe(true);
      expect(await membership.json()).toEqual([{ team_id: teamId }]);
      const edit = page.getByRole('button', { name: 'Edit Mode', exact: true });
      await edit.click();
      await expect(moved).toBeVisible();
      await page.reload();
      await edit.click();
      await expect(moved).toBeVisible();
      expect(writes).toHaveLength(1);
    } finally {
      release();
      page.off('request', countWrite);
      await page.unroute(savedTeamNames);
    }
  }
);

When('I rename a synced team using the Teams page', async ({ page }) => {
  const names = stateOf(page).teamNames;
  if (!names?.length) throw new Error('Expected the synced teams from the previous step');
  const previous = names[0];
  const renamed = previous + ' Renamed';
  const { token, anonKey } = await adminSession(page);
  async function savedTeam(name: string) {
    const response = await page.request.get(`${stackUrl()}/rest/v1/teams`, {
      params: {
        select: 'id,name',
        organization_id: 'eq.' + SEEDED_ADMIN.organizationId,
        name: 'eq.' + name,
      },
      headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
    });
    expect(response.ok()).toBe(true);
    const rows = (await response.json()) as Array<{ id: string; name: string }>;
    expect(rows).toHaveLength(1);
    return rows[0];
  }
  const { id } = await savedTeam(previous);
  await page.getByRole('button', { name: 'Rename team ' + previous, exact: true }).click();
  const input = page.getByRole('textbox', { name: 'New name for team ' + previous, exact: true });
  await input.fill(renamed);
  await input.press('Enter');
  await expect(
    page.getByRole('button', { name: 'Rename team ' + renamed, exact: true })
  ).toBeVisible();
  // A completed generation run contains the historical name. Returning to Teams must
  // display the saved name and prevent re-submitting that historical payload.
  await page.reload();
  await expect(
    page.getByRole('button', { name: 'Rename team ' + renamed, exact: true })
  ).toBeVisible();
  await expect(page.getByRole('button', { name: 'Sync to Supabase' })).toHaveCount(0);
  expect(await savedTeam(renamed)).toEqual({ id, name: renamed });
  // A newly generated roster is a legitimate save. Verify its actual stored name and identity,
  // since a directory lookup could mask a stale name in the preview.
  await page.goto('/workflow');
  await page.getByRole('button', { name: '2. Teaming & Analysis' }).click();
  page.once('dialog', (dialog) => dialog.accept());
  await page.getByRole('button', { name: 'Re-run Teaming', exact: true }).click();
  await expect(page.getByText(/Team review staged: \d+ teams?/)).toBeVisible();
  await expect(page.getByRole('button', { name: /^Rename team / })).toHaveCount(0);
  await page.getByRole('button', { name: 'Sync to Supabase' }).click();
  await expect(page.getByText(/Team review applied\./)).toBeVisible();
  expect(await savedTeam(renamed)).toEqual({ id, name: renamed });
  stateOf(page).teamNames = [renamed, ...names.slice(1)];
  stateOf(page).rename = { id, previous, renamed };
});

Then('I review and restore both names from team history', async ({ page }) => {
  const rename = stateOf(page).rename;
  if (!rename) throw new Error('Expected the team whose name was changed');
  const { id, previous, renamed } = rename;
  await page.goto('/team/' + id);
  await expect(page.getByRole('heading', { name: renamed, exact: true })).toBeVisible();
  await page.getByRole('tab', { name: /^Roster/ }).click();
  await page.getByRole('button', { name: 'View roster history' }).click();
  const change = page
    .locator('ol > li')
    .filter({ has: page.getByText('name · ' + previous + ' → ' + renamed, { exact: true }) });
  for (const [side, current, proposed] of [
    ['before', renamed, previous],
    ['after', previous, renamed],
  ]) {
    // Both choices refer to the original edit, even after a new restore revision appears.
    const version = change.filter({ hasNotText: 'restored from revision' });
    await expect(version).toHaveCount(1);
    await version.getByRole('button', { name: new RegExp('Review ' + side + ' revision') }).click();
    const dialog = page.getByRole('dialog', { name: 'Review version restore' });
    await expect(
      dialog.getByText('name · ' + current + ' → ' + proposed, { exact: true })
    ).toBeVisible();
    const confirm = dialog.getByRole('button', { name: 'Confirm restore' });
    await expect(confirm).toBeDisabled();
    await dialog.getByRole('checkbox').check();
    await confirm.click();
    await expect(page.getByText(/^Restored in revision [1-9][0-9]*\.$/)).toBeVisible();
    await expect(page.getByRole('heading', { name: proposed, exact: true })).toBeVisible();
  }
  await page.reload();
  await expect(page.getByRole('heading', { name: renamed, exact: true })).toBeVisible();
});

async function expectWeekOneShortage(page: Page) {
  const card = page.getByRole('article', { name: 'Unscheduled matchups' });
  await expect(card.getByRole('heading', { name: 'Week 1' })).toBeVisible();
  const teams = stateOf(page).teamNames ?? [];
  expect(teams).toHaveLength(2);
  for (const name of teams) await expect(card).toContainText(name);
  await expect(card).toContainText('no-slot-available');
}

When('I generate and apply the game schedule with only a week-two slot', async ({ page }) => {
  await page.goto('/schedule/game');
  const run = page.getByRole('button', { name: 'Generate Schedule' });
  await expect(run).toBeEnabled({ timeout: 30_000 });
  await run.click();
  await expectWeekOneShortage(page);
  await page.getByRole('button', { name: 'Apply Schedule', exact: true }).click();
  await expect(page.getByText('Game schedule applied', { exact: true })).toBeVisible();
});

Then('the unscheduled week-one pairing names both teams after a reload', async ({ page }) => {
  await page.reload();
  await expectWeekOneShortage(page);
});

Then(
  'the practice persistence endpoint stores the supplied completion as both run timestamps',
  async ({ request }) => {
    const url = stackUrl();
    const apikey = process.env.E2E_REAL_BACKEND_ANON_KEY;
    if (!apikey) throw new Error('The test stack needs a public API key');
    const login = await request.post(url + '/auth/v1/token?grant_type=password', {
      headers: { apikey },
      data: { email: 'e2e-permits-admin@example.test', password: SEEDED_ADMIN.password },
    });
    expect(login.status()).toBe(200);
    const session = await login.json();
    const headers = { apikey, Authorization: 'Bearer ' + session.access_token };
    const runId = crypto.randomUUID();
    const completedAt = '2026-04-11T10:29:00.000Z';
    const day = (offset: number) =>
      new Date(Date.now() + offset * 86400000).toISOString().slice(0, 10);
    const saved = await request.post(url + '/functions/v1/practice-persistence', {
      headers,
      timeout: BACKEND_TIMEOUT,
      data: {
        snapshot: {
          lastRunId: runId,
          payload: {
            assignmentRows: [
              {
                team_id: 'e2e0d100-0000-4000-8000-000000000002',
                practice_slot_id: 'e2e0d300-0000-4000-8000-000000000002',
                effective_date_range: '[' + day(0) + ',' + day(8) + ')',
              },
            ],
          },
        },
        runMetadata: {
          seasonSettingsId: 'e2e0c000-0000-4000-8000-000000000002',
          completedAt,
          createdBy: session.user.id,
        },
      },
    });
    expect(saved.status()).toBe(200);
    expect((await saved.json()).runId).toBe(runId);
    const persisted = await request.get(
      url + '/rest/v1/scheduler_runs?id=eq.' + runId + '&select=started_at,completed_at',
      { headers }
    );
    expect(persisted.status()).toBe(200);
    const rows = await persisted.json();
    expect(rows).toHaveLength(1);
    expect(new Date(rows[0].started_at).toISOString()).toBe(completedAt);
    expect(new Date(rows[0].completed_at).toISOString()).toBe(completedAt);
  }
);

When('I auto-generate the practice schedule and apply it', async ({ page }) => {
  await page.goto('/schedule/practice');
  const run = page.getByRole('button', { name: 'Run auto-scheduler optimization' });
  await expect(run).toBeEnabled({ timeout: 60_000 });
  await run.click();

  const review = page.getByRole('region', { name: 'Practice schedule review' });
  await expect(review.getByText(/\d+ assignments are staged for persistence\./)).toBeVisible({
    timeout: BACKEND_TIMEOUT,
  });
  await review.getByRole('button', { name: 'Apply Schedule' }).click();
  await expect(review.getByRole('heading', { name: 'Practice Schedule Applied' })).toBeVisible({
    timeout: BACKEND_TIMEOUT,
  });
  await expect(review.getByRole('alert')).toHaveCount(0);
});

Then(
  'changing a saved practice between manual and automatic survives a reload',
  async ({ page }) => {
    await page.goto('/schedule/practice');
    const edit = page.getByRole('button', { name: 'Enter Manual Override' });
    const grid = page.getByRole('region', { name: 'Practice assignments' });
    await edit.click();
    const automatic = grid.getByRole('button', { name: /^Manual choice:/, pressed: false }).first();
    await expect(automatic).toBeVisible();
    const label = await automatic.getAttribute('aria-label');
    if (!label) throw new Error('The saved practice has no manual-choice control name.');
    const mark = grid.getByRole('button', { name: label, exact: true });
    await expect(mark).toHaveCount(1);
    for (const next of [true, false]) {
      await expect(mark).toHaveAttribute('aria-pressed', String(!next));
      await mark.click();
      await expect(mark).toHaveAttribute('aria-pressed', String(next));
      const review = page.getByRole('region', { name: 'Practice schedule review' });
      await review.getByRole('button', { name: 'Apply Schedule' }).click();
      await expect(review.getByRole('heading', { name: 'Practice Schedule Applied' })).toBeVisible({
        timeout: BACKEND_TIMEOUT,
      });
      await page.reload();
      await edit.click();
      await expect(mark).toHaveAttribute('aria-pressed', String(next));
    }
  }
);

/** Rows of a CSV, honouring quoted cells, quotes and newlines inside them (formatCsv's escaping). */
function csvRows(text: string): string[][] {
  const rows: string[][] = [];
  let row: string[] = [];
  let cell = '';
  let quoted = false;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text[i];
    if (quoted) {
      if (ch === '"' && text[i + 1] === '"') {
        cell += '"';
        i += 1;
      } else if (ch === '"') quoted = false;
      else cell += ch;
    } else if (ch === '"') quoted = true;
    else if (ch === ',') {
      row.push(cell);
      cell = '';
    } else if (ch === '\n' || ch === '\r') {
      if (ch === '\r' && text[i + 1] === '\n') i += 1;
      row.push(cell);
      rows.push(row);
      row = [];
      cell = '';
    } else cell += ch;
  }
  if (cell !== '' || row.length > 0) {
    row.push(cell);
    rows.push(row);
  }
  return rows;
}

Then('the master schedule export lists a practice for every synced team', async ({ page }) => {
  const teamNames = stateOf(page).teamNames ?? [];
  expect(teamNames.length, 'a previous step read the synced teams').toBeGreaterThan(1);
  await page.goto('/exports');
  await page.getByTestId('generate-csvs-btn').click();
  const download = page.getByRole('button', { name: 'Download Master CSV' });
  await expect(download).toBeVisible({ timeout: 30_000 });
  const [file] = await Promise.all([page.waitForEvent('download'), download.click()]);
  const chunks = await (await file.createReadStream()).toArray();
  const [header, ...rows] = csvRows(Buffer.concat(chunks).toString('utf8'));

  const teamName = header.indexOf('Team Name');
  const eventType = header.indexOf('Event Type');
  expect(teamName, `Team Name column in ${header.join(',')}`).toBeGreaterThanOrEqual(0);
  expect(eventType, `Event Type column in ${header.join(',')}`).toBeGreaterThanOrEqual(0);
  const practiced = rows
    .filter((cells) => cells[eventType] === 'Practice')
    .map((cells) => cells[teamName]);
  expect(practiced.length, 'practice rows in the master CSV').toBeGreaterThan(0);
  // The same teams, by name, as the teams page listed after the sync: none
  // missing, none unnamed, none the page did not show.
  expect([...new Set(practiced)].sort()).toEqual([...teamNames].sort());
});

/** The Exports panel's upload line, whichever it is now: uploading, uploaded or failed. */
async function uploadStatus(page: Page): Promise<string> {
  const lines = await page
    .getByText(/^(Uploading to Storage\.\.\.|Uploaded \d+ files|Upload failed:)/)
    .allInnerTexts();
  return lines.join(' | ');
}

When("an upload to Storage is refused for one team's file", async ({ page }) => {
  const teamNames = stateOf(page).teamNames ?? [];
  expect(teamNames.length, 'a previous step read the synced teams').toBeGreaterThan(1);
  // The first team file's upload is answered as Storage answers a refusal;
  // every other request, the cleanup's DELETE included, reaches the stack.
  let refused = 0;
  const teamUpload = (url: URL) =>
    url.pathname.includes('/storage/v1/object/exports/') && url.pathname.includes('/teams/');
  await page.route(teamUpload, async (route) => {
    if (route.request().method() !== 'POST' || refused > 0) return route.continue();
    refused += 1;
    return route.fulfill({
      status: 403,
      contentType: 'application/json',
      body: JSON.stringify({
        statusCode: '403',
        error: 'Unauthorized',
        message: 'refused by the scenario (one team file)',
      }),
    });
  });
  try {
    await page.getByRole('button', { name: 'Upload to Storage' }).click();
    await expect
      .poll(() => uploadStatus(page), { timeout: BACKEND_TIMEOUT })
      .toMatch(/^Upload failed:/);
  } finally {
    await page.unroute(teamUpload);
  }
  expect(refused, 'exactly one team file was refused').toBe(1);
  const status = await uploadStatus(page);
  expect(status).toContain(`Upload failed: 1 of ${teamNames.length + 1} files were not uploaded (`);
  expect(status).toContain('refused by the scenario (one team file)');
  expect(status).toContain(
    `The ${teamNames.length} that uploaded were removed, so nothing was published. ` +
      'No published baseline was recorded.'
  );
});

When('I upload the exports to Storage', async ({ page }) => {
  const teamNames = stateOf(page).teamNames ?? [];
  expect(teamNames.length, 'a previous step read the synced teams').toBeGreaterThan(1);
  // On /exports with the CSVs generated, as the previous step left it.
  await page.getByRole('button', { name: 'Upload to Storage' }).click();
  // Polled, so a failure is reported in the page's own words, and a line
  // left by an earlier attempt is not taken for this one's.
  await expect
    .poll(() => uploadStatus(page), { timeout: BACKEND_TIMEOUT })
    .toMatch(/^Uploaded \d+ files to 'exports' bucket\./);
  const uploaded = page.getByText(/Uploaded \d+ files to 'exports' bucket\./);
  // The master CSV and one per synced team, and the publication recorded.
  await expect(uploaded).toContainText(
    `Uploaded ${teamNames.length + 1} files to 'exports' bucket. Recorded as published baseline v`
  );
});

/**
 * The seeded administrator's own session on the stack, signed in through the
 * auth API with the seed's password: what a read the page offers no screen
 * for is made as (the exports bucket's listing, the audit log). Every such
 * read goes through the same RLS and Storage policies as the app's.
 */
const adminSessions = new WeakMap<Page, { token: string; anonKey: string }>();
async function adminSession(page: Page): Promise<{ token: string; anonKey: string }> {
  // One sign-in per scenario: the stack allows 30 a 5 minutes per address.
  const cached = adminSessions.get(page);
  if (cached) return cached;
  const anonKey = process.env.E2E_REAL_BACKEND_ANON_KEY ?? '';
  const response = await page.request.post(`${stackUrl()}/auth/v1/token?grant_type=password`, {
    headers: { apikey: anonKey, 'Content-Type': 'application/json' },
    data: { email: SEEDED_ADMIN.email, password: SEEDED_ADMIN.password },
    timeout: BACKEND_TIMEOUT,
  });
  const body = (await response.json()) as { access_token?: string; user?: { id?: string } };
  expect(response.status(), JSON.stringify(body)).toBe(200);
  expect(body.user?.id, 'the session is the seeded administrator').toBe(SEEDED_ADMIN.userId);
  const session = { token: body.access_token ?? '', anonKey };
  adminSessions.set(page, session);
  return session;
}

/**
 * The objects (not folders) directly in the `folder` of the exports bucket, as
 * the admin lists them (supabase-js `list(folder)`'s request).
 */
async function listExports(page: Page, folder: string): Promise<string[]> {
  const { token, anonKey } = await adminSession(page);
  const response = await page.request.post(`${stackUrl()}/storage/v1/object/list/exports`, {
    headers: { apikey: anonKey, Authorization: `Bearer ${token}` },
    data: { prefix: folder, limit: 1000, offset: 0, sortBy: { column: 'name', order: 'asc' } },
    timeout: BACKEND_TIMEOUT,
  });
  const body = (await response.json()) as { name: string; id: string | null }[];
  expect(response.status(), JSON.stringify(body)).toBe(200);
  // A folder is listed with a null id.
  return body.filter((entry) => entry.id !== null).map((entry) => entry.name);
}

Then('none of those files is left in the exports bucket', async ({ page }) => {
  // Read with the admin's session through the Storage API, which is also the
  // path the cleanup's DELETE took (the bucket's admin DELETE policy).
  const org = SEEDED_ADMIN.organizationId;
  expect(await listExports(page, org), `master CSVs under ${org}/`).toEqual([]);
  expect(await listExports(page, `${org}/teams`), `team files under ${org}/teams/`).toEqual([]);
});

Then(
  "the exports bucket holds the master schedule and a file per synced team, under the organization's folder",
  async ({ page }) => {
    const teamNames = stateOf(page).teamNames ?? [];
    expect(teamNames.length, 'a previous step read the synced teams').toBeGreaterThan(1);
    const org = SEEDED_ADMIN.organizationId;
    const masters = await listExports(page, org);
    expect(masters, `the master CSV under ${org}/`).toEqual([
      expect.stringMatching(/^master-schedule-[\dT-]+Z\.csv$/),
    ]);
    const stamp = masters[0].replace(/^master-schedule-/, '');
    const teamFiles = await listExports(page, `${org}/teams`);
    // One per synced team, each carrying the master's stamp: the same upload.
    expect(teamFiles).toHaveLength(teamNames.length);
    for (const name of teamFiles) {
      expect(name.endsWith(`-${stamp}`), `${name} carries the stamp ${stamp}`).toBe(true);
    }
  }
);

/** The local stack's API, as the job exported it (playwright.config.ts). */
function stackUrl(): string {
  const url = process.env.E2E_REAL_BACKEND_SUPABASE_URL?.replace(/\/+$/, '');
  if (!url) throw new Error('E2E_REAL_BACKEND_SUPABASE_URL is not set');
  return url;
}

/**
 * Every function supabase/config.toml declares, with its verify_jwt flag: the
 * registry the deploy job reads, so a function added there is covered here
 * without anyone remembering to list it.
 */
function configuredFunctions(): { name: string; verifyJwt: boolean }[] {
  const toml = readFileSync(path.resolve('supabase/config.toml'), 'utf8');
  const found: { name: string; verifyJwt: boolean }[] = [];
  let current: { name: string; verifyJwt: boolean } | null = null;
  for (const line of toml.split('\n')) {
    const header = /^\[(.+)\]\s*$/.exec(line.trim());
    if (header) {
      const fn = /^functions\.([\w-]+)$/.exec(header[1]);
      current = fn ? { name: fn[1], verifyJwt: false } : null;
      if (current) found.push(current);
      continue;
    }
    const flag = /^verify_jwt\s*=\s*(true|false)\s*$/.exec(line.trim());
    if (current && flag) current.verifyJwt = flag[1] === 'true';
  }
  return found;
}

const edgeFindings = new WeakMap<object, string[]>();

When(
  'I call, as a caller with no session, every function the Supabase config marks verify_jwt',
  async ({ request }) => {
    const gated = configuredFunctions().filter((fn) => fn.verifyJwt);
    // Enumerated from the config, so an empty list is a parse failure, not a pass.
    expect(gated.length, 'verify_jwt functions found in supabase/config.toml').toBeGreaterThan(4);
    const anonKey = process.env.E2E_REAL_BACKEND_ANON_KEY ?? '';
    const findings: string[] = [];
    for (const fn of gated) {
      // What supabase-js sends with no session: the anon key as the bearer.
      // It passes the gateway's JWT check, so the function itself must boot
      // and refuse; a gateway 401 alone would pass a function that cannot boot.
      const response = await request.post(`${stackUrl()}/functions/v1/${fn.name}`, {
        headers: {
          'Content-Type': 'application/json',
          apikey: anonKey,
          Authorization: `Bearer ${anonKey}`,
        },
        data: {},
        timeout: BACKEND_TIMEOUT,
      });
      const text = await response.text();
      let refusal: unknown;
      try {
        const body = JSON.parse(text) as { message?: unknown; error?: unknown };
        refusal = body.message ?? body.error;
      } catch (error) {
        if (!(error instanceof SyntaxError)) throw error;
        refusal = undefined;
      }
      if (response.status() !== 401 || refusal !== 'Unauthorized') {
        findings.push(`${fn.name}: ${response.status()} ${text.slice(0, 200)}`);
      }
    }
    edgeFindings.set(request, findings);
  }
);

Then('each one refuses it itself, as unauthorized', async ({ request }) => {
  const findings = edgeFindings.get(request);
  expect(findings, 'a previous step called the functions').toBeDefined();
  expect(findings).toEqual([]);
});

Then(
  'calendar-feed, which config.toml leaves open, answers an unknown token with a 404',
  async ({ request }) => {
    const feed = configuredFunctions().find((fn) => fn.name === 'calendar-feed');
    expect(feed, 'calendar-feed in supabase/config.toml').toBeDefined();
    expect(feed?.verifyJwt).toBe(false);
    const response = await request.get(
      `${stackUrl()}/functions/v1/calendar-feed?token=e2e-unknown-calendar-token`,
      { timeout: BACKEND_TIMEOUT }
    );
    expect(response.status(), await response.text()).toBe(404);
  }
);
