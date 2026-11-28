const HISTORY_PAGE_SIZE = 10;

export const APPLIED_IMPORT_KINDS = {
  fields: {
    label: 'Fields',
    jobType: 'fields',
    finalized: 'field_finalize',
    rollback: 'field_rollback',
  },
  coaches: {
    label: 'Coaches',
    jobType: 'registration',
    finalized: 'coach_finalize',
    rollback: 'coach_rollback',
  },
  field_availability: {
    label: 'Field availability',
    jobType: 'field_availability',
    finalized: 'availability_finalize',
    rollback: 'availability_rollback',
  },
};

/** An applied receipt belongs to the signed-in uploader, organization and season. */
export async function readAppliedImportHistory(
  client,
  { organizationId, seasonId, userId, type, page }
) {
  const kind = Object.hasOwn(APPLIED_IMPORT_KINDS, type) && APPLIED_IMPORT_KINDS[type];
  if (!kind || !organizationId || !seasonId || !userId || !Number.isSafeInteger(page) || page < 0) {
    throw new Error('Choose an organization, season and import type to view applied imports.');
  }
  const start = page * HISTORY_PAGE_SIZE;
  const { data, error } = await client
    .from('import_jobs')
    .select(
      'id,organization_id,season_settings_id,created_by,storage_path,status,completed_at,warning_summary'
    )
    .eq('organization_id', organizationId)
    .eq('season_settings_id', seasonId)
    .eq('created_by', userId)
    .eq('job_type', kind.jobType)
    .not('warning_summary->' + kind.finalized, 'is', null)
    .in('status', ['completed', 'completed_with_warnings', 'needs_fix'])
    .order('completed_at', { ascending: false, nullsFirst: false })
    .order('id', { ascending: false })
    .range(start, start + HISTORY_PAGE_SIZE);
  if (error) throw new Error(error.message || 'The applied import history could not be read.');
  if (!Array.isArray(data)) throw new Error('The applied import history could not be read.');
  const rows = data.slice(0, HISTORY_PAGE_SIZE).map((job) => {
    if (
      !job?.id ||
      job.organization_id !== organizationId ||
      job.season_settings_id !== seasonId ||
      job.created_by !== userId ||
      !job.warning_summary?.[kind.finalized]
    ) {
      throw new Error('An import in this history could not be identified.');
    }
    const receipt = job.warning_summary[kind.rollback];
    const rolledBack =
      receipt?.status === 'rolled_back' ||
      (type === 'field_availability' && job.status === 'needs_fix' && Boolean(receipt));
    const partial = Boolean(receipt) && !rolledBack;
    const status = rolledBack
      ? 'Rolled back'
      : partial
        ? 'Rollback incomplete'
        : job.status === 'completed_with_warnings'
          ? 'Applied with warnings'
          : job.status === 'completed'
            ? 'Applied'
            : 'Needs attention';
    return {
      id: job.id,
      organizationId,
      seasonId,
      type,
      status,
      receipt,
      canRollBack: !rolledBack && ['completed', 'completed_with_warnings'].includes(job.status),
      fileName:
        (typeof job.storage_path === 'string' && job.storage_path.split('/').pop()) ||
        'Filename unavailable',
      completedAt: job.completed_at,
    };
  });
  return { rows, hasNext: data.length > HISTORY_PAGE_SIZE };
}
