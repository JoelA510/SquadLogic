import React, { useEffect, useRef, useState } from 'react';
import { isAdminRole } from '../../constants/permissions.js';
import { useAuth } from '../../contexts/AuthContext.jsx';
import { useImport } from '../../contexts/ImportContext.jsx';
import { useOrganization } from '../../contexts/OrganizationContext.jsx';
import { useDemo } from '../../hooks/useDemo.js';
import { supabase } from '../../lib/supabaseClient.js';
import {
  APPLIED_IMPORT_KINDS,
  readAppliedImportHistory,
} from '../../utils/appliedImportHistory.js';
import Button from '../ui/Button.jsx';
import Modal from '../ui/Modal.jsx';

function displayTime(value) {
  const date = value ? new Date(value) : null;
  return date && Number.isFinite(date.getTime()) ? date.toLocaleString() : 'Time unavailable';
}

function rollbackOutcome(receipt) {
  if (receipt?.status === 'rolled_back') return 'Rolled back.';
  if (receipt?.blocked_records > 0) {
    const details = Array.isArray(receipt.blocked) ? receipt.blocked : receipt.blocked?.sample;
    const reasons = [
      ...new Set(
        (Array.isArray(details) ? details : [])
          .map(
            (item) => typeof item?.reason === 'string' && item.reason.trim().replaceAll('_', ' ')
          )
          .filter(Boolean)
      ),
    ];
    const count = receipt.blocked_records;
    const explanation = reasons.length ? ` (${reasons.join(', ')})` : '';
    return `${count} ${count === 1 ? 'record remains' : 'records remain'}${explanation}.`;
  }
  if (receipt?.blocked_assigned_coaches > 0) {
    const count = receipt.blocked_assigned_coaches;
    return `${count} assigned ${count === 1 ? 'coach remains' : 'coaches remain'}. Remove their assignments before retrying.`;
  }
  return 'The rollback did not finish. Review the current result before retrying.';
}

function ScopedHistory({ organizationId, season, userId }) {
  const { rollbackImport, isImporting } = useImport();
  const [expanded, setExpanded] = useState(false);
  const [kind, setKind] = useState('fields');
  const [page, setPage] = useState(0);
  const [revision, setRevision] = useState(0);
  const [result, setResult] = useState(null);
  const [readError, setReadError] = useState('');
  const [selected, setSelected] = useState(null);
  const [pending, setPending] = useState(false);
  const [actionError, setActionError] = useState('');
  const [notice, setNotice] = useState(null);
  const outcome = useRef(null);
  const cancel = useRef(null);
  const requestKey = [kind, page, revision].join('/');

  useEffect(() => {
    if (notice) outcome.current?.focus();
  }, [notice]);

  useEffect(() => {
    if (!expanded) return undefined;
    let current = true;
    setReadError('');
    readAppliedImportHistory(supabase, {
      organizationId,
      seasonId: season.id,
      userId,
      type: kind,
      page,
    }).then(
      (data) => {
        if (current) setResult({ ...data, key: requestKey });
      },
      (error) => {
        if (current) setReadError(error.message || 'The applied import history could not be read.');
      }
    );
    return () => {
      current = false;
    };
  }, [expanded, organizationId, season.id, userId, kind, page, requestKey]);

  async function confirm() {
    if (pending || !selected?.canRollBack) return;
    setPending(true);
    setActionError('');
    try {
      const receipt = await rollbackImport(selected.type, selected);
      setNotice({ text: `${selected.fileName} — ${rollbackOutcome(receipt)}` });
      setSelected(null);
      setRevision((n) => n + 1);
    } catch (error) {
      setActionError(error.message || 'The import could not be rolled back.');
    } finally {
      setPending(false);
    }
  }

  const entries = result?.key === requestKey && !readError ? result : null;
  return (
    <section
      className="glass-panel p-4 sm:p-6 rounded-xl border border-border-subtle mb-6"
      aria-label="Applied import history"
    >
      <Button
        variant="secondary"
        aria-expanded={expanded}
        onClick={() => {
          setExpanded(!expanded);
          setResult(null);
        }}
      >
        Review applied imports
      </Button>
      {expanded && (
        <div className="mt-4 space-y-4">
          <label className="block">
            <span className="block text-sm font-medium text-text-primary mb-1">Import type</span>
            <select
              className="select"
              value={kind}
              onChange={(event) => {
                setKind(event.target.value);
                setPage(0);
                setNotice(null);
              }}
            >
              {Object.entries(APPLIED_IMPORT_KINDS).map(([value, config]) => (
                <option key={value} value={value}>
                  {config.label}
                </option>
              ))}
            </select>
          </label>
          <p className="text-sm text-text-secondary">Your imports for {season.name || season.id}</p>
          {notice && (
            <p ref={outcome} tabIndex={-1} role="status">
              {notice.text}
            </p>
          )}
          {readError ? (
            <div>
              <p role="alert">{readError}</p>
              <Button variant="secondary" onClick={() => setRevision((n) => n + 1)}>
                Retry history
              </Button>
            </div>
          ) : !entries ? (
            <p role="status">Loading applied imports…</p>
          ) : (
            <>
              {entries.rows.length ? (
                <ul className="divide-y divide-border-subtle">
                  {entries.rows.map((job) => (
                    <li
                      key={job.id}
                      className="flex flex-wrap items-center justify-between gap-3 py-3"
                    >
                      <div className="min-w-0">
                        <p className="font-semibold text-text-primary break-words">
                          {job.fileName}
                        </p>
                        <p className="text-sm text-text-secondary">
                          {displayTime(job.completedAt)} · {job.status}
                        </p>
                      </div>
                      <Button
                        variant="secondary"
                        size="sm"
                        onClick={() => {
                          setSelected(job);
                          setActionError('');
                        }}
                      >
                        Review {job.fileName}
                      </Button>
                    </li>
                  ))}
                </ul>
              ) : (
                <p>No applied imports of this type on this page.</p>
              )}
              {(page > 0 || entries.hasNext) && (
                <div className="flex items-center gap-3">
                  <Button
                    variant="secondary"
                    disabled={!page}
                    onClick={() => setPage((n) => n - 1)}
                  >
                    Previous page
                  </Button>
                  <span>Page {page + 1}</span>
                  <Button
                    variant="secondary"
                    disabled={!entries.hasNext}
                    onClick={() => setPage((n) => n + 1)}
                  >
                    Next page
                  </Button>
                </div>
              )}
            </>
          )}
        </div>
      )}
      <Modal
        open={Boolean(selected)}
        onClose={() => {
          if (!pending) setSelected(null);
        }}
        title="Review applied import"
        initialFocusRef={cancel}
        footer={
          <>
            <Button
              ref={cancel}
              variant="secondary"
              disabled={pending}
              onClick={() => setSelected(null)}
            >
              {selected?.canRollBack ? 'Cancel' : 'Close'}
            </Button>
            {selected?.canRollBack && (
              <Button variant="danger" disabled={pending || isImporting} onClick={confirm}>
                Confirm rollback
              </Button>
            )}
          </>
        }
      >
        {selected && (
          <div className="space-y-2">
            <p className="font-semibold break-words">{selected.fileName}</p>
            <p>
              {APPLIED_IMPORT_KINDS[selected.type].label} · {season.name || season.id}
            </p>
            <p>
              {displayTime(selected.completedAt)} · {selected.status}
            </p>
            <p className="text-sm text-text-secondary break-all">Import ID {selected.id}</p>
            {selected.status === 'Rollback incomplete' && (
              <p>{rollbackOutcome(selected.receipt)}</p>
            )}
            {selected.canRollBack && (
              <p>Confirming rolls back the changes recorded for this file.</p>
            )}
            {actionError && <p role="alert">{actionError}</p>}
          </div>
        )}
      </Modal>
    </section>
  );
}

export default function AppliedImportHistory() {
  const { user } = useAuth();
  const { currentOrganization, currentSeasonSetting, orgMember } = useOrganization();
  const { isDemo } = useDemo();
  if (
    isDemo ||
    !isAdminRole(orgMember?.role) ||
    !currentOrganization?.id ||
    !currentSeasonSetting?.id ||
    !user?.id
  )
    return null;
  return (
    <ScopedHistory
      key={[currentOrganization.id, currentSeasonSetting.id, user.id].join('/')}
      organizationId={currentOrganization.id}
      season={currentSeasonSetting}
      userId={user.id}
    />
  );
}
