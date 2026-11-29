/**
 * Practice Persistence Edge Function
 * Self-contained handler — all logic inlined for Deno Edge runtime compatibility.
 * Security: org membership validation (C-1), rate limiting (M-4), payload validation.
 */
import { serve } from 'https://deno.land/std@0.223.0/http/server.ts';
import { z } from 'https://deno.land/x/zod@v3.22.4/mod.ts';
import { createClient, type SupabaseClient } from 'https://esm.sh/@supabase/supabase-js@2.45.3';
import {
  getUserFromRequest,
  getUserOrgIds,
  resolveOrgIdsFromTeamIds,
  verifyOrgAdmin,
  createUserClient,
  corsHeaders,
  jsonResponse,
} from '../_shared/auth.ts';
import { checkRateLimit, rateLimitExceededResponse } from '../_shared/rateLimit.ts';
import { logFailure, withFailureLogging } from '../_shared/logtail.ts';
import { buildPracticeEnactRecordSchema } from '../_shared/practice-enact-record.ts';
import { enactBodyRefusal, repairErrorResponse } from '../_shared/practice-repair-errors.ts';

// ── Inlined constants & config ──────────────────────────────────────────────
const DEFAULT_ALLOWED_ROLES = ['authenticated', 'service_role', 'admin', 'scheduler'];

function parseAllowedRolesEnv(
  value: string | undefined | null,
  { fallbackRoles = DEFAULT_ALLOWED_ROLES } = {}
): string[] {
  let roles: string[];
  if (value === undefined || value === null) {
    roles = fallbackRoles;
  } else {
    roles = value.split(',');
  }
  const normalized = roles.map((r) => r.trim().toLowerCase()).filter((r) => r.length > 0);
  if (normalized.length === 0) throw new Error('at least one allowed role is required');
  return normalized;
}

// ── Payload schema (Zod) ────────────────────────────────────────────────────
// 8.6 3b PR 11b: the enact audit record (plan §5), the strict twin of core
// PracticeEnactRecordSchema; tests/practiceEnactSchemaDrift.test.js pins them.
// Above `const Uuid`: tests/practiceRepairAdapter.test.js evaluates the block
// from there to PersistencePayloadSchema as the repair schema alone.
export const PracticeEnactSchema = buildPracticeEnactRecordSchema(z);

// 8.6 PR 3b PR 6: the writer-v3 repair arguments, validated here and passed
// through unchanged to persist_practice_schedule, which re-checks every one.
const Uuid = z.string().uuid();
const IsoDate = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
export const PracticeRepairSchema = z
  .object({
    unlock: z
      .array(z.object({ assignment_id: Uuid, reason: z.string().trim().min(1).max(500) }).strict())
      .default([]),
    closes: z.array(z.object({ assignment_id: Uuid, last_day: IsoDate }).strict()).default([]),
    exceptions: z
      .array(
        z
          .object({
            // 8.9 PR 6b: an existing row by id, OR a row this same save
            // places, by its (team, slot, range) key -- exactly one.
            assignment_id: Uuid.optional(),
            new_assignment: z
              .object({
                team_id: Uuid,
                practice_slot_id: Uuid,
                effective_date_range: z.string().min(1).max(64),
              })
              .strict()
              .optional(),
            window: z.string().min(1).max(64),
            kind: z.enum(['relocated', 'time_tbd']),
            practice_slot_id: Uuid.optional(),
            // The DB CHECK's list (20261002000000); tests/practiceWriterV3.test.js
            // pins it to that CHECK and to core PRACTICE_TBD_REASON.
            tbd_reason: z
              .enum([
                'no-legal-slot-at-venue',
                'contended',
                'change-budget',
                'objective-preferred-tbd',
                'coach-preference',
                'declined',
                'past-sunset',
                'sunset-unknown',
              ])
              .optional(),
            cause_kind: z.enum(['blackout', 'retirement', 'daylight']).optional(),
            cause_id: Uuid.optional(),
          })
          .strict()
          .refine((e) => (e.assignment_id === undefined) !== (e.new_assignment === undefined), {
            message: 'name the row by exactly one of assignment_id and new_assignment',
          })
          .refine((e) => (e.kind === 'relocated') === (e.practice_slot_id !== undefined), {
            message: 'practice_slot_id is required for, and only for, a relocated exception',
          })
          .refine((e) => (e.kind === 'time_tbd') === (e.tbd_reason !== undefined), {
            message: 'tbd_reason is required for, and only for, a time_tbd exception',
          })
          // practice_exceptions_daylight_shape (20261002000000), checked here too.
          .refine(
            (e) =>
              e.cause_kind !== 'daylight' ||
              (e.kind === 'time_tbd' &&
                e.cause_id === undefined &&
                (e.tbd_reason === 'past-sunset' || e.tbd_reason === 'sunset-unknown')),
            { message: 'a daylight exception is a past-sunset TIME TBD with no cause_id' }
          )
      )
      .default([]),
    withdrawExceptions: z.array(z.object({ exception_id: Uuid }).strict()).default([]),
    baseFingerprint: z
      .string()
      .regex(/^[0-9a-f]{32}$/)
      .optional(),
  })
  .strict();

const PersistencePayloadSchema = z.object({
  snapshot: z.object({
    payload: z.object({
      assignmentRows: z.array(
        z.object({ team_id: z.string(), practice_slot_id: z.string() }).passthrough()
      ),
    }),
    lastRunId: z.string().nullish(),
    runId: z.string().nullish(),
  }),
  overrides: z.array(z.unknown()).optional(),
  runMetadata: z.record(z.unknown()).optional(),
  repair: PracticeRepairSchema.optional(),
  enact: PracticeEnactSchema.optional(),
});

// ── Inlined persistence logic ───────────────────────────────────────────────

function evaluateOverrides(overrides: unknown[] = []): { pending: number } {
  return {
    pending: overrides.reduce((count: number, entry: unknown) => {
      if (!entry || typeof entry !== 'object') return count;
      const status =
        (typeof (entry as Record<string, unknown>).status === 'string' &&
          ((entry as Record<string, unknown>).status as string).trim().toLowerCase()) ||
        'pending';
      return status === 'pending' ? count + 1 : count;
    }, 0),
  };
}

interface RunMetadata {
  runId?: string;
  seasonSettingsId?: string;
  parameters?: Record<string, unknown>;
  metrics?: Record<string, unknown>;
  results?: Record<string, unknown>;
  createdBy?: string;
  startedAt?: string;
  completedAt?: string;
}

async function resolveOrgIdFromSeasonSettingsId(
  supabaseClient: SupabaseClient,
  seasonSettingsId: string
): Promise<string | null> {
  const { data, error } = await supabaseClient
    .from('season_settings')
    .select('organization_id')
    .eq('id', seasonSettingsId)
    .single();

  if (error) {
    throw error;
  }

  return (data as { organization_id?: string } | null)?.organization_id ?? null;
}

async function persistPracticeSnapshot(
  supabaseClient: SupabaseClient,
  snapshot: {
    payload: { assignmentRows: Record<string, unknown>[] };
    lastRunId?: string | null;
    runId?: string | null;
  },
  runMetadata: RunMetadata = {},
  now: Date = new Date(),
  repair?: z.infer<typeof PracticeRepairSchema>,
  enact?: z.infer<typeof PracticeEnactSchema>
) {
  const { assignmentRows } = snapshot.payload;
  const effectiveRunId = runMetadata.runId ?? snapshot.lastRunId ?? snapshot.runId;

  // R3 Follow-up: Fetch season settings for timezone/schoolDayEnd
  if (runMetadata.seasonSettingsId) {
    const { data: settings } = await supabaseClient
      .from('season_settings')
      .select('timezone, school_day_end')
      .eq('id', runMetadata.seasonSettingsId)
      .single();

    if (settings) {
      runMetadata.parameters = {
        ...(runMetadata.parameters || {}),
        timezone: (settings as Record<string, unknown>).timezone,
        schoolDayEnd: (settings as Record<string, unknown>).school_day_end,
      };
    }
  }

  const completedAt = runMetadata.completedAt ?? now.toISOString();
  const runData = effectiveRunId
    ? {
        id: effectiveRunId,
        run_type: 'practice',
        season_settings_id: runMetadata.seasonSettingsId,
        status: 'completed',
        parameters: runMetadata.parameters ?? {},
        metrics: runMetadata.metrics ?? {},
        results: runMetadata.results ?? {},
        created_by: runMetadata.createdBy ?? 'system',
        started_at: runMetadata.startedAt ?? completedAt,
        completed_at: completedAt,
        updated_at: now.toISOString(),
      }
    : {
        run_type: 'practice',
        // #64: the RPC scopes its prune to this season and refuses without it.
        season_settings_id: runMetadata.seasonSettingsId,
        status: 'completed',
        updated_at: now.toISOString(),
      };

  // Without a `repair` body the call carries exactly the v2 argument set
  // (run_data, assignments, allow_empty), so an ordinary save still works
  // against a database that has not yet applied 20260929000000 -- the Edge
  // deploy can reach production before the migration does. The v3 keys are
  // sent only with a repair, which needs 20260929000000 applied.
  // tests/practiceWriterV3.test.js pins this key set.
  //
  // 8.6 3b PR 11b: an enact goes to the wrapper `enact_practice_recommendation`
  // instead, which takes the season lock, checks the commit gate, idempotency
  // and "only this series", calls the writer unchanged and audits
  // `practice.recommendation_enacted` in the same transaction. The handler has
  // already refused an enact with no repair body or no base fingerprint.
  const { data, error } =
    enact && repair
      ? await supabaseClient.rpc('enact_practice_recommendation', {
          run_data: runData,
          assignments: assignmentRows,
          unlock: repair.unlock,
          closes: repair.closes,
          exceptions: repair.exceptions,
          base_fingerprint: repair.baseFingerprint ?? null,
          enact,
        })
      : await supabaseClient.rpc('persist_practice_schedule', {
          run_data: runData,
          assignments: assignmentRows,
          allow_empty: false,
          ...(repair
            ? {
                unlock: repair.unlock,
                closes: repair.closes,
                exceptions: repair.exceptions,
                withdraw_exceptions: repair.withdrawExceptions,
                base_fingerprint: repair.baseFingerprint ?? null,
              }
            : {}),
        });

  if (error) throw error;

  // #64: the RPC returns jsonb -- the run id, the rows this save superseded,
  // the manual rows it deliberately kept, and whether it could audit.
  // A bare uuid is what the RPC returned before 20260924000000; read either,
  // so this function and the migration need not deploy in the same instant.
  const report = (typeof data === 'string' ? { run_id: data } : (data ?? {})) as {
    run_id?: string;
    superseded_count?: number;
    retained_manual?: unknown[];
    retained_manual_count?: number;
    teams_without_practice?: Array<{ team_id: string; team_name: string; had_prior_rows: boolean }>;
    teams_time_tbd?: unknown[];
    unlocked?: unknown[];
    closed?: unknown[];
    exceptions_recorded?: unknown[];
    exceptions_withdrawn?: unknown[];
    fingerprint?: string | null;
    audited?: boolean;
    audit_gap?: string | null;
    idempotent?: boolean;
    enact_audited?: boolean;
  };

  return {
    status: 'success',
    runId: effectiveRunId ?? report.run_id ?? null,
    supersededCount: report.superseded_count ?? 0,
    retainedManualCount: report.retained_manual_count ?? 0,
    retainedManual: report.retained_manual ?? [],
    // Every season team the save left with no practice, from the roster. The
    // pre-20260924000000 uuid result carries none, so it reads as empty.
    teamsWithoutPractice: report.teams_without_practice ?? [],
    teamsTimeTbd: report.teams_time_tbd ?? [],
    unlocked: report.unlocked ?? [],
    closed: report.closed ?? [],
    exceptionsRecorded: report.exceptions_recorded ?? [],
    exceptionsWithdrawn: report.exceptions_withdrawn ?? [],
    fingerprint: report.fingerprint ?? null,
    audited: report.audited ?? false,
    auditGap: report.audit_gap ?? null,
    message: 'Persistence successful.',
    syncedAt: now.toISOString(),
    // Only an enact reports these, so an ordinary save's key set is unchanged.
    ...(enact
      ? { idempotent: report.idempotent ?? false, enactAudited: report.enact_audited ?? false }
      : {}),
  };
}

// ── Handler setup ───────────────────────────────────────────────────────────

type HttpHandler = (request: Request) => Response | Promise<Response>;

const supabaseUrl = Deno.env.get('SUPABASE_URL');
const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
const anonKey = Deno.env.get('SUPABASE_ANON_KEY');
const allowedRoles = parseAllowedRolesEnv(Deno.env.get('PRACTICE_PERSISTENCE_ALLOWED_ROLES'));

let handler: HttpHandler;

if (!supabaseUrl || !serviceRoleKey || !anonKey) {
  console.error(
    'Missing SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY or SUPABASE_ANON_KEY for practice persistence function.'
  );
  // Wrapped like the real handler, so every request this misconfigured
  // function refuses reaches BetterStack with a request ID (the console line
  // above prints once, at boot).
  handler = withFailureLogging('practice-persistence', async (req: Request, logCtx) => {
    // A CORS preflight is not a call; log the requests that are.
    if (req.method !== 'OPTIONS') {
      await logFailure(
        logCtx,
        'Supabase service configuration is missing',
        new Error('Missing SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY or SUPABASE_ANON_KEY.')
      );
    }
    return jsonResponse(
      { status: 'error', message: 'Supabase service configuration is missing.' },
      500
    );
  });
} else {
  const serviceClient = createClient(supabaseUrl, serviceRoleKey, {
    global: { fetch },
    auth: { persistSession: false },
  });

  handler = withFailureLogging('practice-persistence', async (req: Request, logCtx) => {
    // CORS preflight
    if (req.method === 'OPTIONS') {
      return new Response('ok', { headers: corsHeaders });
    }
    if (req.method !== 'POST') {
      return jsonResponse({ status: 'error', message: 'Method not allowed' }, 405);
    }

    // 1. Authenticate user
    const user = await getUserFromRequest(req, serviceClient);
    if (!user) {
      return jsonResponse({ status: 'error', message: 'Unauthorized' }, 401);
    }

    // 1b. Rate limit
    const rateCheck = checkRateLimit(user.id);
    if (!rateCheck.allowed) {
      return rateLimitExceededResponse(rateCheck);
    }

    // 1c. Role check
    const userRole =
      ((user as unknown as Record<string, unknown>).role as string) ?? 'authenticated';
    const effectiveRole =
      (((user as unknown as Record<string, unknown>).app_metadata as Record<string, unknown>)
        ?.role as string) ?? userRole;
    if (!allowedRoles.includes(effectiveRole)) {
      return jsonResponse(
        { status: 'error', message: `Role "${effectiveRole}" is not authorized.` },
        403
      );
    }

    // 2. Validate payload
    let body: z.infer<typeof PersistencePayloadSchema>;
    try {
      const clone = req.clone();
      const raw = await clone.json();
      const parsed = PersistencePayloadSchema.safeParse(raw);
      if (!parsed.success) {
        return jsonResponse(
          { status: 'error', message: 'Invalid payload', issues: parsed.error.issues },
          400
        );
      }
      body = parsed.data;
    } catch {
      return jsonResponse({ status: 'error', message: 'Invalid JSON' }, 400);
    }

    // 3. Verify organization membership via assignment → team chain
    const userOrgIds = await getUserOrgIds(serviceClient, user.id);
    if (userOrgIds.length === 0) {
      return jsonResponse(
        { status: 'error', message: 'User is not a member of any organization' },
        403
      );
    }

    const assignmentRows = body.snapshot.payload.assignmentRows;
    const seasonSettingsId =
      typeof body.runMetadata?.seasonSettingsId === 'string'
        ? body.runMetadata.seasonSettingsId
        : undefined;

    // #64: a save now REPLACES the season's practice schedule, so it needs a
    // season to scope that to, and an empty one would remove every auto row
    // in it. The RPC refuses both; refusing here makes them a 400, not a 500.
    if (!seasonSettingsId) {
      return jsonResponse(
        { status: 'error', message: 'runMetadata.seasonSettingsId is required' },
        400
      );
    }
    if (assignmentRows.length === 0) {
      return jsonResponse(
        {
          status: 'error',
          message:
            'Refusing to save an empty practice schedule: it would remove every auto assignment in the season.',
        },
        400
      );
    }

    const seasonOrgId = await resolveOrgIdFromSeasonSettingsId(serviceClient, seasonSettingsId);
    if (!seasonOrgId || !userOrgIds.includes(seasonOrgId)) {
      return jsonResponse(
        { status: 'error', message: 'Access denied: season belongs to a different organization' },
        403
      );
    }
    logCtx.organizationId = seasonOrgId;

    // #64: a save now DELETES the season's superseded rows. The RPC requires an
    // org admin of any caller with a uid, but this function calls it with the
    // service-role client, which the RPC exempts -- so the same rule is
    // enforced here, or any member could erase a season's practices.
    if (!(await verifyOrgAdmin(serviceClient, user.id, seasonOrgId))) {
      return jsonResponse(
        {
          status: 'error',
          message: 'Access denied: only an organization admin can replace a practice schedule',
        },
        403
      );
    }

    // 8.6 3b PR 11b: an enact body's cross-field refusals, only once the
    // caller is known to be an admin of the season's organisation.
    const enactRefusal = enactBodyRefusal(body);
    if (enactRefusal) {
      return jsonResponse({ status: 'error', message: enactRefusal }, 400);
    }

    const teamIds = [...new Set(assignmentRows.map((r) => r.team_id).filter(Boolean))] as string[];
    if (teamIds.length > 0) {
      const targetOrgIds = await resolveOrgIdsFromTeamIds(serviceClient, teamIds);
      const unauthorized = targetOrgIds.filter((oid) => !userOrgIds.includes(oid));
      if (unauthorized.length > 0) {
        return jsonResponse(
          { status: 'error', message: 'Access denied: data belongs to a different organization' },
          403
        );
      }
    }

    // 4. Check for pending overrides
    const { pending } = evaluateOverrides(body.overrides ?? []);
    if (pending > 0) {
      return jsonResponse(
        {
          status: 'blocked',
          message: `${pending} manual override${pending === 1 ? ' is' : 's are'} still pending review.`,
          pendingOverrides: pending,
        },
        409
      );
    }

    // 5. Persist -- AS THE CALLER (#64). The save deletes the season's
    // superseded practices, and the service-role client would carry that
    // DELETE past the RPC's admin check (which exempts service_role), past the
    // `practice_assignments_write_admin` policy, and past `record_audit_event`
    // (no uid to attribute). The user client puts all three on this path;
    // `verifyOrgAdmin` above stays as the early 403. The RPC also writes the
    // `practice.saved` and per-row `practice.superseded` audit rows itself,
    // so this function no longer records its own.
    const userClient = createUserClient(req, supabaseUrl, anonKey);
    try {
      const result = await persistPracticeSnapshot(
        userClient,
        body.snapshot as Parameters<typeof persistPracticeSnapshot>[1],
        (body.runMetadata ?? {}) as RunMetadata,
        new Date(),
        body.repair,
        body.enact
      );

      return jsonResponse(result, 200);
    } catch (error) {
      // 8.6 3b PR 11b (plan §4): a repair call's refusals are told apart --
      // a stale fingerprint is a 409 the client re-judges, not a crash. An
      // ordinary save keeps the 500 below, unchanged. Only a failure is
      // logged as one: a mapped refusal (4xx) is an answer, not an error.
      if (body.repair) {
        const mapped = repairErrorResponse(error);
        if (mapped.status >= 500) await logFailure(logCtx, 'Practice repair failed', error);
        return jsonResponse(mapped.body, mapped.status);
      }
      await logFailure(logCtx, 'Practice persistence failed', error);
      return jsonResponse(
        {
          status: 'error',
          message: (error as Error)?.message || 'Failed to persist practice snapshot.',
        },
        500
      );
    }
  });
}

serve(handler);
