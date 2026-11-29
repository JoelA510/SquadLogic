import React from 'react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import AppliedImportHistory from '../frontend/src/components/import/AppliedImportHistory.jsx';
import * as historyClient from '../frontend/src/utils/appliedImportHistory.js';
import { mockSupabase } from '../frontend/src/lib/mockSupabaseClient.js';
import { MOCK_ORG_ID, MOCK_SEASON_ID } from '../frontend/src/lib/mockSeedIds.js';

const scope = vi.hoisted(() => ({
  org: '',
  season: '',
  role: 'admin',
  user: 'operator',
  rollback: vi.fn(),
}));
vi.mock('../frontend/src/contexts/OrganizationContext.jsx', () => ({
  useOrganization: () => ({
    currentOrganization: { id: scope.org },
    currentSeasonSetting: { id: scope.season, name: 'Example season' },
    orgMember: { role: scope.role },
  }),
}));
vi.mock('../frontend/src/contexts/AuthContext.jsx', () => ({
  useAuth: () => ({ user: { id: scope.user } }),
}));
vi.mock('../frontend/src/contexts/ImportContext.jsx', () => ({
  useImport: () => ({ rollbackImport: scope.rollback }),
}));

function job(id, overrides = {}) {
  return {
    id,
    organization_id: MOCK_ORG_ID,
    season_settings_id: MOCK_SEASON_ID,
    created_by: 'operator',
    job_type: 'fields',
    status: 'completed',
    storage_path: 'imports/operator/same.csv',
    completed_at: '2026-11-15T12:00:00Z',
    warning_summary: { field_finalize: { inserted_fields: 1 } },
    ...overrides,
  };
}
function seed(jobs) {
  window.__saveMockDB__({ ...window.__MOCK_DB__, import_jobs: jobs });
}
const read = (type = 'fields', page = 0) =>
  historyClient.readAppliedImportHistory(mockSupabase, {
    organizationId: scope.org,
    seasonId: scope.season,
    userId: scope.user,
    type,
    page,
  });

describe('applied import history', () => {
  afterEach(() => vi.restoreAllMocks());
  beforeEach(async () => {
    Object.assign(scope, {
      org: MOCK_ORG_ID,
      season: MOCK_SEASON_ID,
      role: 'admin',
      user: 'operator',
    });
    scope.rollback.mockReset();
    sessionStorage.clear();
    window.__MOCK_DB__ = undefined;
    await mockSupabase.from('import_jobs').select('id');
  });

  it('finds only the selected season, uploader, organization and finalizer, including coaches in registration jobs', async () => {
    seed([
      job('field'),
      job('wrong-org', { organization_id: 'another' }),
      job('wrong-season', { season_settings_id: 'another' }),
      job('unknown-season', { season_settings_id: null }),
      job('other-uploader', { created_by: 'another' }),
      job('unapplied', { status: 'ready_to_apply' }),
      job('player', { job_type: 'registration', warning_summary: { player_finalize: {} } }),
      job('coach', { job_type: 'registration', warning_summary: { coach_finalize: {} } }),
      job('availability', {
        job_type: 'field_availability',
        warning_summary: {
          availability_finalize: { invalid_rows: 0 },
          availability_rollback: { deleted_profiles: 1 },
        },
        status: 'needs_fix',
      }),
    ]);
    expect((await read()).rows.map((r) => r.id)).toEqual(['field']);
    expect((await read('coaches')).rows.map((r) => r.id)).toEqual(['coach']);
    expect((await read('field_availability')).rows).toMatchObject([
      { id: 'availability', canRollBack: false, status: 'Rolled back' },
    ]);
  });

  it('pages in completion order with a stable tie breaker, preserving distinct identical filenames', async () => {
    seed([
      ...Array.from({ length: 12 }, (_, i) =>
        job(String(i).padStart(2, '0'), {
          completed_at: i === 0 ? '2026-11-17T12:00:00Z' : '2026-11-15T12:00:00Z',
        })
      ),
      job('unknown-time', { completed_at: null }),
    ]);
    const first = await read();
    const second = await read('fields', 1);
    expect(first.hasNext).toBe(true);
    expect(first.rows.map((r) => r.id)).toEqual([
      '00',
      '11',
      '10',
      '09',
      '08',
      '07',
      '06',
      '05',
      '04',
      '03',
    ]);
    expect(second.hasNext).toBe(false);
    expect(second.rows.map((r) => r.id)).toEqual(['02', '01', 'unknown-time']);
  });

  it('names the exact job, permits cancellation, and keeps a refused confirmation available to retry', async () => {
    seed([
      job('chosen', {
        status: 'completed_with_warnings',
        warning_summary: {
          field_finalize: {},
          field_rollback: {
            status: 'completed_with_warnings',
            blocked_records: 1,
            blocked: { sample: [{ kind: 'fields', id: 'field-1', reason: 'bookings_exist' }] },
          },
        },
      }),
    ]);
    scope.rollback
      .mockRejectedValueOnce(new Error('Saved import is busy'))
      .mockResolvedValueOnce({ status: 'rolled_back' });
    render(<AppliedImportHistory />);
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    const review = await screen.findByRole('button', { name: 'Review same.csv' });
    fireEvent.click(review);
    let dialog = screen.getByRole('dialog');
    expect(dialog).toHaveTextContent('Import ID chosen');
    expect(dialog).toHaveTextContent('1 record remains (bookings exist).');
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toHaveFocus();
    fireEvent.click(within(dialog).getByRole('button', { name: 'Cancel' }));
    expect(scope.rollback).not.toHaveBeenCalled();
    fireEvent.click(review);
    dialog = screen.getByRole('dialog');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Confirm rollback' }));
    expect(await within(dialog).findByRole('alert')).toHaveTextContent('Saved import is busy');
    fireEvent.click(within(dialog).getByRole('button', { name: 'Confirm rollback' }));
    await waitFor(() => expect(screen.queryByRole('dialog')).toBeNull());
    expect(scope.rollback).toHaveBeenLastCalledWith(
      'fields',
      expect.objectContaining({
        id: 'chosen',
        organizationId: MOCK_ORG_ID,
        seasonId: MOCK_SEASON_ID,
      })
    );
    expect(screen.getByText('same.csv — Rolled back.')).toBeVisible();
    await waitFor(() => expect(screen.getByText('same.csv — Rolled back.')).toHaveFocus());
  });

  it('announces the reasons in a live field rollback result', async () => {
    seed([job('held-slots')]);
    scope.rollback.mockResolvedValue({
      status: 'completed_with_warnings',
      blocked_records: 2,
      blocked: [
        { kind: 'game_slots', id: 'game-slot-1', reason: 'game_slot_in_use' },
        { kind: 'practice_slots', id: 'practice-slot-1', reason: 'practice_slot_in_use' },
      ],
    });
    render(<AppliedImportHistory />);
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Review same.csv' }));
    fireEvent.click(
      within(screen.getByRole('dialog')).getByRole('button', { name: 'Confirm rollback' })
    );
    const notice = await screen.findByText(
      'same.csv — 2 records remain (game slot in use, practice slot in use).'
    );
    await waitFor(() => expect(notice).toHaveFocus());
  });

  it('recovers a failed history read without invoking rollback', async () => {
    seed([job('saved')]);
    vi.spyOn(historyClient, 'readAppliedImportHistory').mockRejectedValueOnce(
      new Error('History unavailable')
    );
    render(<AppliedImportHistory />);
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('History unavailable');
    fireEvent.click(screen.getByRole('button', { name: 'Retry history' }));
    expect(await screen.findByRole('button', { name: 'Review same.csv' })).toBeVisible();
    expect(scope.rollback).not.toHaveBeenCalled();
  });

  it.each([
    [1, '1 assigned coach remains.'],
    [2, '2 assigned coaches remain.'],
  ])('identifies %i assigned coaches in the stored receipt', async (count, message) => {
    seed([
      job('coach-held', {
        job_type: 'registration',
        status: 'completed_with_warnings',
        warning_summary: {
          coach_finalize: {},
          coach_rollback: { status: 'completed_with_warnings', blocked_assigned_coaches: count },
        },
      }),
    ]);
    render(<AppliedImportHistory />);
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    fireEvent.change(screen.getByRole('combobox', { name: 'Import type' }), {
      target: { value: 'coaches' },
    });
    fireEvent.click(await screen.findByRole('button', { name: 'Review same.csv' }));
    const review = screen.getByRole('dialog');
    expect(review).toHaveTextContent(message);
    expect(within(review).getByRole('button', { name: 'Confirm rollback' })).toBeEnabled();
    expect(scope.rollback).not.toHaveBeenCalled();
  });

  it('removes a reviewed row on a season switch or loss of the admin role', async () => {
    seed([job('first')]);
    const { rerender } = render(<AppliedImportHistory />);
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Review same.csv' }));
    expect(screen.getByRole('dialog')).toBeVisible();
    scope.season = 'next';
    rerender(<AppliedImportHistory />);
    expect(screen.queryByRole('dialog')).toBeNull();
    fireEvent.click(screen.getByRole('button', { name: 'Review applied imports' }));
    expect(await screen.findByText('No applied imports of this type on this page.')).toBeVisible();
    scope.role = 'viewer';
    rerender(<AppliedImportHistory />);
    expect(screen.queryByRole('button', { name: 'Review applied imports' })).toBeNull();
    expect(scope.rollback).not.toHaveBeenCalled();
  });
});
