/**
 * SubmissionHistoryView.tsx
 * ---------------------------------------------------------------------------
 * Dual Submission History Views for KEITH People & Access Portal:
 *  - HR Mode ("Submitted Hires & Dates"): Clean HR/IT onboarding tracker
 *    reading onboarding items from /api/submissions (columns: Employee Name &
 *    Title, Department & Office, Start Date, Status `Awaiting IT Setup` vs
 *    `Completed`, and Assigned Email shown to IT always when set and to HR
 *    only once Completed). Includes "+ New Hire Request" button when empty.
 *  - IT Mode ("Audit Ledger & History"): 4 compact KPI summary cards above
 *    unified searchable/filterable Onboarding (#327864) + Offboarding (#FC8473)
 *    audit ledger, Show Dry-Run Simulations toggle (OFF by default), and
 *    slide-over View Receipt drawer.
 * ---------------------------------------------------------------------------
 */

import { useMemo, useState } from 'react';
import {
  Calendar,
  CalendarCheck2,
  CalendarClock,
  Check,
  ClipboardCopy,
  ClipboardList,
  Edit3,
  ExternalLink,
  Eye,
  FlaskConical,
  History,
  LoaderCircle,
  Lock,
  Mail,
  PhoneCall,
  RefreshCw,
  Search,
  ShieldCheck,
  Smartphone,
  Trash2,
  UserCheck,
  UserCog,
  UserMinus,
  UserPlus,
  Users,
  X,
} from 'lucide-react';
import type { CalendarInviteStatus, PortalRole, PortalSubmissionRecord } from '../types/portal';
import {
  formatLicenseTierLabel,
  getRequestedMobileEquipment,
  isPersonalPhoneAppsRequested,
  isStartingWithin48Hours,
  sanitizeMobileDevices,
} from '../utils/keithPortalBuilders';

function formatCalendarStatusBadge(status?: CalendarInviteStatus): { label: string; className: string } {
  switch (status) {
    case 'Created':
      return { label: 'Created', className: 'bg-[#327864] text-white' };
    case 'DryRunCreated':
      return { label: 'Dry-Run Created (Self Only)', className: 'bg-amber-600 text-white' };
    case 'DryRunSkipped':
      return { label: 'Dry-Run Skipped', className: 'bg-[#536E83] text-white' };
    case 'PermissionRequired':
      return { label: 'Permission Required (403)', className: 'bg-amber-500 text-white' };
    case 'Failed':
      return { label: 'Failed', className: 'bg-[#FC8473] text-white' };
    case 'Skipped':
    default:
      return { label: status || 'Skipped', className: 'bg-gray-500 text-white' };
  }
}

function formatCalendarWindow(start?: string | null, end?: string | null): string {
  if (!start) return '—';
  const [datePart, startTimeRaw] = start.split('T');
  const startHm = (startTimeRaw || '').slice(0, 5);
  const endHm = end && end.includes('T') ? end.split('T')[1].slice(0, 5) : '';
  if (datePart && startHm && endHm) return `${datePart} · ${startHm}–${endHm} ET`;
  if (datePart && startHm) return `${datePart} · ${startHm} ET`;
  return start;
}

function formatStamp(iso?: string): string {
  if (!iso) return '—';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' });
}

export interface SubmissionHistoryViewProps {
  mode: 'HR' | 'IT';
  /** Effective role of the viewer (IT can toggle Show Dry-Run Tests & delete dry-run rows). */
  viewerRole?: PortalRole;
  submissions: PortalSubmissionRecord[];
  loading?: boolean;
  onRefresh?: () => void;
  onEditHrRequest?: (record: PortalSubmissionRecord) => void;
  onOpenInItQueue?: (record: PortalSubmissionRecord) => void;
  onCreateNewHire?: () => void;
  onDeleteDryRun?: (handoffId: string) => Promise<void>;
  onRescheduleStartDate?: (record: PortalSubmissionRecord) => void;
}

export default function SubmissionHistoryView({
  mode,
  viewerRole,
  submissions,
  loading = false,
  onRefresh,
  onEditHrRequest,
  onOpenInItQueue,
  onCreateNewHire,
  onDeleteDryRun,
  onRescheduleStartDate,
}: SubmissionHistoryViewProps) {
  const effectiveViewerRole: PortalRole = viewerRole ?? mode;
  const [search, setSearch] = useState('');
  const [workflowFilter, setWorkflowFilter] = useState<'ALL' | 'Onboarding' | 'Offboarding' | 'ProfileChange' | 'TempLeave' | 'DriveAccess'>('ALL');
  const [showDryRuns, setShowDryRuns] = useState(false);
  const [copiedEmailId, setCopiedEmailId] = useState<string | null>(null);
  const [deletingId, setDeletingId] = useState<string | null>(null);
  const [drawerRecord, setDrawerRecord] = useState<PortalSubmissionRecord | null>(null);
  const activeDrawerRecord = useMemo(
    () =>
      drawerRecord
        ? submissions.find((s) => s.handoffId === drawerRecord.handoffId) ?? drawerRecord
        : null,
    [drawerRecord, submissions],
  );

  const handleDeleteRow = async (handoffId: string) => {
    if (!onDeleteDryRun || deletingId) return;
    setDeletingId(handoffId);
    try {
      await onDeleteDryRun(handoffId);
      if (drawerRecord?.handoffId === handoffId) setDrawerRecord(null);
    } finally {
      setDeletingId(null);
    }
  };

  const kpiMetrics = useMemo(() => {
    let liveTotal = 0;
    let liveOnboardings = 0;
    let liveOffboardings = 0;
    let dryRuns = 0;
    for (const s of submissions) {
      if (s.isDryRun) {
        dryRuns += 1;
      } else {
        liveTotal += 1;
        if (s.workflowType === 'Onboarding') liveOnboardings += 1;
        else if (s.workflowType === 'Offboarding') liveOffboardings += 1;
      }
    }
    return { liveTotal, liveOnboardings, liveOffboardings, dryRuns };
  }, [submissions]);

  const visibleRows = useMemo(() => {
    const q = search.trim().toLowerCase();
    return submissions
      .filter((row) => {
        if (mode === 'HR') {
          if (row.workflowType !== 'Onboarding') return false;
          if (row.isDryRun && !(effectiveViewerRole === 'IT' && showDryRuns)) return false;
        } else {
          if (!showDryRuns && row.isDryRun) return false;
          if (workflowFilter !== 'ALL' && row.workflowType !== workflowFilter) return false;
        }
        if (!q) return true;
        const hay = `${row.employeeName} ${row.title} ${row.assignedEmail} ${row.proposedEmail ?? ''} ${row.employmentType ?? ''} ${row.orientationMode ?? ''} ${row.department} ${row.location} ${row.submittedByName} ${row.submittedByEmail} ${row.executedByName ?? ''}`.toLowerCase();
        return hay.includes(q);
      })
      .sort((a, b) => Date.parse(b.updatedAt || b.createdAt) - Date.parse(a.updatedAt || a.createdAt));
  }, [submissions, mode, effectiveViewerRole, showDryRuns, workflowFilter, search]);

  const copyEmail = async (id: string, email: string) => {
    try {
      await navigator.clipboard.writeText(email);
      setCopiedEmailId(id);
      setTimeout(() => setCopiedEmailId(null), 1800);
    } catch {
      /* ignore */
    }
  };

  /* ======================= SUBMITTED HIRES & DATES (HR WORKSPACE) ======================= */
  if (mode === 'HR') {
    return (
      <div className="min-h-full bg-[#F8FAFC] px-6 py-6" data-testid="hr-submission-history">
        <div className="mx-auto max-w-[1440px] space-y-5">
          <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-gray-200 bg-white px-6 py-4 shadow-sm">
            <div className="flex items-center gap-3">
              <div className="flex h-10 w-10 items-center justify-center rounded-xl bg-[#327864] text-white shadow-xs">
                <CalendarCheck2 className="h-5 w-5 text-[#A0DDCF]" />
              </div>
              <div>
                <h2 className="text-base font-bold text-[#4C4256]">Submitted Hires &amp; Dates</h2>
                <p className="text-xs text-gray-500">
                  Track submitted new hire requests, start dates, setup status, and assigned KEITH email addresses.
                </p>
              </div>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              {effectiveViewerRole === 'IT' && (
                <label
                  data-testid="hr-history-show-dryrun-toggle"
                  className="inline-flex cursor-pointer items-center gap-1.5 rounded-lg border border-amber-200 bg-amber-50/70 px-3 py-1.5 text-xs font-semibold text-amber-900"
                >
                  <input
                    type="checkbox"
                    checked={showDryRuns}
                    onChange={(e) => setShowDryRuns(e.target.checked)}
                    className="h-3.5 w-3.5 rounded accent-amber-600"
                  />
                  <FlaskConical className="h-3.5 w-3.5 text-amber-600" />
                  Show Dry-Run Tests
                </label>
              )}
              <div className="relative">
                <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                <input
                  type="text"
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                  placeholder="Search new hires…"
                  className="rounded-lg border border-gray-300 bg-white py-1.5 pl-9 pr-3 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-64"
                />
              </div>
              {onRefresh && (
                <button
                  type="button"
                  onClick={onRefresh}
                  disabled={loading}
                  className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
                >
                  <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} /> Refresh
                </button>
              )}
              {onCreateNewHire && (
                <button
                  type="button"
                  onClick={onCreateNewHire}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-[#327864] px-3.5 py-1.5 text-xs font-bold text-white shadow-xs transition hover:bg-[#286352]"
                >
                  <UserPlus className="h-3.5 w-3.5" /> + New Hire Request
                </button>
              )}
            </div>
          </div>

          <div className="overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-sm">
            {visibleRows.length === 0 ? (
              <div className="px-6 py-14 text-center" data-testid="hr-history-empty-state">
                <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-[#327864]/10 text-[#327864]">
                  <CalendarCheck2 className="h-6 w-6" />
                </div>
                <h3 className="mt-3 text-sm font-bold text-[#4C4256]">
                  {search.trim() ? 'No matching hires found' : 'No onboarding requests submitted yet'}
                </h3>
                <p className="mt-1 text-xs text-gray-500">
                  {search.trim()
                    ? 'Try adjusting your search query.'
                    : 'Submit a new hire request to track start dates, IT setup progress, and assigned KEITH emails here.'}
                </p>
                {onCreateNewHire && !search.trim() && (
                  <button
                    type="button"
                    onClick={onCreateNewHire}
                    data-testid="hr-history-empty-new-hire-btn"
                    className="mt-4 inline-flex items-center gap-1.5 rounded-xl bg-[#327864] px-4 py-2 text-xs font-bold text-white shadow-sm transition hover:bg-[#286352]"
                  >
                    <UserPlus className="h-4 w-4" /> + New Hire Request
                  </button>
                )}
              </div>
            ) : (
              <div className="overflow-x-auto">
                <table className="w-full text-left text-xs">
                  <thead className="border-b border-gray-200 bg-[#4C4256] text-[11px] font-bold uppercase tracking-wide text-white">
                    <tr>
                      <th className="px-5 py-3">Employee Name &amp; Title</th>
                      <th className="px-5 py-3">Type &amp; Orientation</th>
                      <th className="px-5 py-3">Department &amp; Office</th>
                      <th className="px-5 py-3">Start Date</th>
                      <th className="px-5 py-3">Status</th>
                      <th className="px-5 py-3">Assigned Email</th>
                      <th className="px-5 py-3 text-right">Actions</th>
                    </tr>
                  </thead>
                  <tbody className="divide-y divide-gray-100">
                    {visibleRows.map((row) => {
                      const isDone = row.status === 'Completed';
                      const resolvedEmail = (row.assignedEmail || row.proposedEmail || '').trim();
                      const empType = row.employmentType || row.hrData?.employmentType || 'Full-Time';
                      const orientMode = row.orientationMode || row.hrData?.orientationMode || 'In-Person';
                      const transNote = row.transitionNotes || row.hrData?.transitionNotes || '';
                      const urgent = !isDone && isStartingWithin48Hours(row.startDate || '');
                      const isDeleting = deletingId === row.handoffId;

                      return (
                        <tr
                          key={row.handoffId}
                          className={row.isDryRun ? 'bg-amber-50/40 hover:bg-amber-50/80' : 'hover:bg-[#F8FAFC]'}
                        >
                          <td className="px-5 py-3.5">
                            <div className="flex flex-wrap items-center gap-1.5">
                              <span className="font-bold text-[#4C4256]">{row.employeeName}</span>
                              {row.isDryRun && (
                                <span className="inline-flex items-center gap-1 rounded-full bg-amber-500 px-2 py-0.5 text-[10px] font-bold text-white">
                                  <FlaskConical className="h-2.5 w-2.5" /> DRY-RUN
                                </span>
                              )}
                              {urgent && (
                                <span className="rounded-full bg-[#FC8473] px-2 py-0.5 text-[10px] font-bold text-white">
                                  Starting &le;48h
                                </span>
                              )}
                            </div>
                            <p className="mt-0.5 text-[11px] text-gray-500">{row.title || '—'}</p>
                          </td>
                          <td className="px-5 py-3.5">
                            <div className="flex flex-wrap items-center gap-1">
                              <span className="rounded-md bg-[#4C4256]/10 px-2 py-0.5 text-[10.5px] font-semibold text-[#4C4256]">
                                {empType}
                              </span>
                              <span
                                className={`rounded-md px-2 py-0.5 text-[10.5px] font-semibold ${
                                  orientMode === 'Virtual'
                                    ? 'bg-[#536E83]/15 text-[#536E83]'
                                    : 'bg-[#A0DDCF]/45 text-[#1f1b24]'
                                }`}
                              >
                                {orientMode}
                              </span>
                            </div>
                            {transNote && (
                              <p className="mt-1 max-w-[200px] truncate text-[10.5px] text-gray-500" title={transNote}>
                                {transNote}
                              </p>
                            )}
                          </td>
                          <td className="px-5 py-3.5">
                            <p className="font-semibold text-[#1f1b24]">{row.department}</p>
                            <p className="text-[11px] text-gray-500">{row.location}</p>
                          </td>
                          <td className="px-5 py-3.5 font-semibold text-[#1f1b24]">
                            <div className="flex flex-wrap items-center gap-1.5">
                              <span>{row.startDate || '—'}</span>
                              {(row.previousStartDate || (row.startDateHistory && row.startDateHistory.length > 0)) && (
                                <span
                                  data-testid={`hr-rescheduled-badge-${row.handoffId}`}
                                  className="rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-900 ring-1 ring-amber-300/60"
                                >
                                  Rescheduled
                                </span>
                              )}
                            </div>
                            {row.previousStartDate && (
                              <p className="mt-0.5 text-[10.5px] font-normal text-gray-500">
                                Was {row.previousStartDate}
                              </p>
                            )}
                          </td>
                          <td className="px-5 py-3.5">
                            {isDone ? (
                              <div>
                                <span className="inline-flex items-center gap-1 rounded-full bg-[#327864] px-2.5 py-0.5 text-[11px] font-bold text-white">
                                  Completed
                                </span>
                                <p className="mt-1 text-[10.5px] text-gray-500">
                                  {formatStamp(row.completedAt || row.updatedAt)}
                                </p>
                              </div>
                            ) : (
                              <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83] px-2.5 py-0.5 text-[11px] font-semibold text-white">
                                Awaiting IT Setup
                              </span>
                            )}
                          </td>
                          <td className="px-5 py-3.5">
                            {resolvedEmail ? (
                              <div className="flex flex-wrap items-center gap-1.5">
                                <span className="font-mono font-bold text-[#327864]">
                                  {resolvedEmail}
                                </span>
                                <span
                                  className={`rounded-full px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide ${
                                    isDone
                                      ? 'bg-[#327864]/15 text-[#327864]'
                                      : 'bg-[#536E83]/15 text-[#536E83]'
                                  }`}
                                >
                                  {isDone ? 'Active' : 'Reserved'}
                                </span>
                                <button
                                  type="button"
                                  onClick={() => void copyEmail(row.handoffId, resolvedEmail)}
                                  className="inline-flex items-center gap-1 rounded-md border border-[#327864]/40 bg-[#A0DDCF]/30 px-2 py-0.5 text-[11px] font-bold text-[#1f1b24] hover:bg-[#A0DDCF]/60"
                                >
                                  {copiedEmailId === row.handoffId ? (
                                    <Check className="h-3 w-3 text-[#327864]" />
                                  ) : (
                                    <ClipboardCopy className="h-3 w-3 text-[#327864]" />
                                  )}
                                  {copiedEmailId === row.handoffId ? 'Copied' : 'Copy'}
                                </button>
                              </div>
                            ) : (
                              <span className="font-medium italic text-[#536E83]">
                                Pending IT Assignment
                              </span>
                            )}
                          </td>
                          <td className="whitespace-nowrap px-5 py-3.5 text-right">
                            <div className="inline-flex items-center gap-1.5">
                              {row.isDryRun && effectiveViewerRole === 'IT' && onDeleteDryRun && (
                                <button
                                  type="button"
                                  disabled={isDeleting}
                                  onClick={() => void handleDeleteRow(row.handoffId)}
                                  data-testid={`hr-history-delete-dryrun-${row.handoffId}`}
                                  className="inline-flex items-center gap-1 rounded-md border border-red-200 bg-white px-2.5 py-1 text-[11px] font-bold text-red-700 hover:bg-red-50 disabled:opacity-60"
                                >
                                  {isDeleting ? (
                                    <LoaderCircle className="h-3 w-3 animate-spin" />
                                  ) : (
                                    <Trash2 className="h-3 w-3" />
                                  )}
                                  Delete Dry-Run
                                </button>
                              )}
                              {onRescheduleStartDate && (
                                <button
                                  type="button"
                                  onClick={() => onRescheduleStartDate(row)}
                                  data-testid={`hr-history-reschedule-${row.handoffId}`}
                                  className="inline-flex items-center gap-1 rounded-md border border-[#536E83]/40 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#536E83] hover:bg-[#536E83]/8"
                                >
                                  <CalendarClock className="h-3 w-3" /> Change Start Date
                                </button>
                              )}
                              {!isDone && onEditHrRequest && (
                                <button
                                  type="button"
                                  onClick={() => onEditHrRequest(row)}
                                  className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#4C4256] hover:bg-gray-50"
                                >
                                  <Edit3 className="h-3 w-3" /> Edit Request
                                </button>
                              )}
                              {!isDone && effectiveViewerRole === 'IT' && onOpenInItQueue && (
                                <button
                                  type="button"
                                  onClick={() => onOpenInItQueue(row)}
                                  className="inline-flex items-center gap-1 rounded-md bg-[#327864] px-2.5 py-1 text-[11px] font-bold text-white hover:bg-[#286352]"
                                >
                                  <UserCheck className="h-3 w-3" /> Complete IT Setup
                                </button>
                              )}
                              {isDone && !row.isDryRun && (
                                <span className="text-[11px] text-gray-400">Provisioned</span>
                              )}
                            </div>
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
            )}
          </div>
        </div>
      </div>
    );
  }

  /* ======================= AUDIT LEDGER & HISTORY (GOVERNANCE) ======================= */
  return (
    <div className="min-h-full bg-[#F8FAFC] px-6 py-6" data-testid="it-submission-history">
      <div className="mx-auto max-w-[1440px] space-y-5">
        {/* 4 Compact Summary KPI Metric Cards */}
        <section
          aria-label="Audit Ledger Summary Metrics"
          data-testid="audit-kpi-strip"
          className="grid grid-cols-2 gap-4 lg:grid-cols-4"
        >
          <div className="rounded-2xl border border-gray-200 bg-white px-4 py-3.5 shadow-xs">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Live Audit Entries
              </span>
              <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-[#4C4256]/10 text-[#4C4256]">
                <ClipboardList className="h-3.5 w-3.5" />
              </span>
            </div>
            <p className="mt-1.5 text-2xl font-extrabold text-[#4C4256]">{kpiMetrics.liveTotal}</p>
            <p className="text-[11px] text-gray-500">Production lifecycle records</p>
          </div>

          <button
            type="button"
            onClick={() => setWorkflowFilter((f) => (f === 'Onboarding' ? 'ALL' : 'Onboarding'))}
            className={`rounded-2xl border px-4 py-3.5 text-left shadow-xs transition ${
              workflowFilter === 'Onboarding'
                ? 'border-[#327864] bg-[#327864]/5 ring-1 ring-[#327864]/30'
                : 'border-gray-200 bg-white hover:border-[#327864]/40'
            }`}
          >
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Onboardings
              </span>
              <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-[#327864]/12 text-[#327864]">
                <UserPlus className="h-3.5 w-3.5" />
              </span>
            </div>
            <p className="mt-1.5 text-2xl font-extrabold text-[#327864]">
              {kpiMetrics.liveOnboardings}
            </p>
            <p className="text-[11px] text-gray-500">Live new-hire entries</p>
          </button>

          <button
            type="button"
            onClick={() => setWorkflowFilter((f) => (f === 'Offboarding' ? 'ALL' : 'Offboarding'))}
            className={`rounded-2xl border px-4 py-3.5 text-left shadow-xs transition ${
              workflowFilter === 'Offboarding'
                ? 'border-[#FC8473] bg-[#FC8473]/8 ring-1 ring-[#FC8473]/40'
                : 'border-gray-200 bg-white hover:border-[#FC8473]/50'
            }`}
          >
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Offboardings
              </span>
              <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-[#FC8473]/15 text-[#FC8473]">
                <UserMinus className="h-3.5 w-3.5" />
              </span>
            </div>
            <p className="mt-1.5 text-2xl font-extrabold text-[#4C4256]">
              {kpiMetrics.liveOffboardings}
            </p>
            <p className="text-[11px] text-gray-500">Live separation records</p>
          </button>

          <button
            type="button"
            onClick={() => setShowDryRuns((v) => !v)}
            className={`rounded-2xl border px-4 py-3.5 text-left shadow-xs transition ${
              showDryRuns
                ? 'border-[#536E83] bg-[#536E83]/8 ring-1 ring-[#536E83]/30'
                : 'border-gray-200 bg-white hover:border-[#536E83]/40'
            }`}
          >
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Dry-Run Runs
              </span>
              <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-[#536E83]/12 text-[#536E83]">
                <FlaskConical className="h-3.5 w-3.5" />
              </span>
            </div>
            <p className="mt-1.5 text-2xl font-extrabold text-[#536E83]">{kpiMetrics.dryRuns}</p>
            <p className="text-[11px] text-gray-500">
              {showDryRuns ? 'Visible in ledger below' : 'Hidden by default · click to toggle'}
            </p>
          </button>
        </section>

        {/* Search & Filter Bar */}
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-gray-200 bg-white px-5 py-3.5 shadow-sm">
          <div className="flex flex-wrap items-center gap-2">
            <div className="inline-flex rounded-xl bg-gray-100 p-1 text-xs font-semibold">
              {(['ALL', 'Onboarding', 'Offboarding', 'ProfileChange', 'TempLeave', 'DriveAccess'] as const).map((f) => (
                <button
                  key={f}
                  type="button"
                  onClick={() => setWorkflowFilter(f)}
                  className={`rounded-lg px-3 py-1 transition ${
                    workflowFilter === f ? 'bg-[#4C4256] text-white shadow-xs' : 'text-gray-600 hover:text-[#4C4256]'
                  }`}
                >
                  {f === 'ALL' ? 'All Workflows' : f === 'ProfileChange' ? 'Profile Change' : f === 'TempLeave' ? 'Temp Leave' : f === 'DriveAccess' ? 'Drive Access' : f}
                </button>
              ))}
            </div>

            <label className="inline-flex cursor-pointer items-center gap-1.5 rounded-lg border border-gray-200 bg-[#F8FAFC] px-3 py-1.5 text-xs font-semibold text-[#536E83]">
              <input
                type="checkbox"
                checked={showDryRuns}
                onChange={(e) => setShowDryRuns(e.target.checked)}
                className="h-3.5 w-3.5 rounded accent-[#536E83]"
              />
              <FlaskConical className="h-3.5 w-3.5" />
              Show Dry-Run Simulations
            </label>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <div className="relative">
              <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
              <input
                type="text"
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                placeholder="Search name, email, dept…"
                className="rounded-lg border border-gray-300 bg-white py-1.5 pl-9 pr-3 text-xs focus:border-[#327864] focus:outline-none sm:w-64"
              />
            </div>

            {onRefresh && (
              <button
                type="button"
                onClick={onRefresh}
                disabled={loading}
                aria-label="Refresh audit ledger"
                className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
              >
                <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
                Refresh
              </button>
            )}
          </div>
        </div>

        <div className="overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-sm">
          {visibleRows.length === 0 ? (
            <div className="px-6 py-12 text-center text-sm text-gray-500">
              No matching audit records found
              {!showDryRuns ? ' (toggle "Show Dry-Run Simulations" to view test runs)' : ''}.
            </div>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs">
                <thead className="border-b border-gray-200 bg-[#4C4256] text-[11px] font-bold uppercase tracking-wide text-white">
                  <tr>
                    <th className="px-4 py-3">Workflow Type</th>
                    <th className="px-4 py-3">Employee &amp; Email</th>
                    <th className="px-4 py-3">Dept / Office</th>
                    <th className="px-4 py-3">HR Submitter</th>
                    <th className="px-4 py-3">IT Executor</th>
                    <th className="px-4 py-3">Completed Timestamp</th>
                    <th className="px-4 py-3">Status</th>
                    <th className="px-4 py-3 text-right">Actions</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-100">
                  {visibleRows.map((row) => {
                    const isOnboard = row.workflowType === 'Onboarding';
                    const rowMobileAssets = sanitizeMobileDevices(row.mobileDevices ?? row.itData?.mobileDevices);
                    const rowRequestedMobile = isOnboard ? getRequestedMobileEquipment(row.hrData) : [];
                    const rowPersonalApps = isOnboard && isPersonalPhoneAppsRequested(row.hrData, row.installMobileApps);
                    return (
                      <tr key={row.handoffId} className="hover:bg-[#F8FAFC]">
                        <td className="px-4 py-3">
                          <div className="flex flex-wrap items-center gap-1">
                            <span
                              className={`inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-[11px] font-bold text-white ${
                                row.workflowType === 'Onboarding'
                                  ? 'bg-[#327864]'
                                  : row.workflowType === 'ProfileChange'
                                    ? 'bg-[#536E83]'
                                    : row.workflowType === 'TempLeave'
                                      ? row.leaveAction === 'Restore'
                                        ? 'bg-[#327864]'
                                        : 'bg-[#4C4256]'
                                      : 'bg-[#FC8473]'
                              }`}
                            >
                              {row.workflowType === 'Onboarding' ? (
                                <UserPlus className="h-3 w-3" />
                              ) : row.workflowType === 'ProfileChange' ? (
                                <UserCog className="h-3 w-3" />
                              ) : row.workflowType === 'TempLeave' ? (
                                <Lock className="h-3 w-3" />
                              ) : (
                                <UserMinus className="h-3 w-3" />
                              )}
                              {row.workflowType === 'ProfileChange'
                                ? 'Profile Change'
                                : row.workflowType === 'TempLeave'
                                  ? `Temp Leave${row.leaveAction ? ` \u00B7 ${row.leaveAction}` : ''}`
                                  : row.workflowType}
                            </span>
                            {row.isDryRun && (
                              <span className="rounded-full bg-[#536E83]/15 px-2 py-0.5 text-[10px] font-bold text-[#536E83]">
                                Dry-Run
                              </span>
                            )}
                          </div>
                          {(rowMobileAssets.length > 0 || rowRequestedMobile.length > 0 || rowPersonalApps) && (
                            <div className="mt-1 flex flex-wrap items-center gap-1">
                              {(rowMobileAssets.length > 0 || rowRequestedMobile.length > 0) && (
                                <span className="inline-flex items-center gap-0.5 rounded-full bg-indigo-100 px-2 py-0.5 text-[9.5px] font-bold text-indigo-800">
                                  <Smartphone className="h-2.5 w-2.5" />
                                  {rowMobileAssets.length > 0
                                    ? `${rowMobileAssets.length} Mobile Asset${rowMobileAssets.length === 1 ? '' : 's'}`
                                    : `Mobile: ${rowRequestedMobile.join(', ')}`}
                                </span>
                              )}
                              {rowPersonalApps && (
                                <span className="rounded-full bg-teal-100 px-2 py-0.5 text-[9.5px] font-bold text-teal-900">
                                  Personal Apps
                                </span>
                              )}
                            </div>
                          )}
                        </td>
                        <td className="px-4 py-3">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <p className="font-bold text-[#4C4256]">{row.employeeName}</p>
                            {isOnboard && (row.previousStartDate || (row.startDateHistory && row.startDateHistory.length > 0)) && (
                              <span
                                data-testid={`audit-rescheduled-badge-${row.handoffId}`}
                                className="rounded-full bg-amber-100 px-2 py-0.5 text-[9.5px] font-bold text-amber-900 ring-1 ring-amber-300/60"
                              >
                                Rescheduled
                              </span>
                            )}
                          </div>
                          <p className="font-mono text-[11px] text-gray-600">
                            {row.assignedEmail || 'Pending IT Assignment'}
                          </p>
                          {isOnboard && row.startDate && (
                            <p className="mt-0.5 text-[10.5px] text-gray-500">
                              Start: <strong className="text-[#1f1b24]">{row.startDate}</strong>
                              {row.previousStartDate ? ` (Was ${row.previousStartDate})` : ''}
                            </p>
                          )}
                        </td>
                        <td className="px-4 py-3">
                          <p className="font-medium text-[#1f1b24]">{row.department}</p>
                          <p className="text-[11px] text-gray-500">{row.location}</p>
                        </td>
                        <td className="px-4 py-3 text-gray-700">{row.submittedByName}</td>
                        <td className="px-4 py-3 text-gray-700">{row.executedByName || '—'}</td>
                        <td className="px-4 py-3 text-gray-600">{formatStamp(row.completedAt || row.updatedAt)}</td>
                        <td className="px-4 py-3">
                          <span
                            className={`inline-flex rounded-full px-2.5 py-0.5 text-[11px] font-bold text-white ${
                              row.status === 'Completed'
                                ? 'bg-[#327864]'
                                : row.status === 'SentForIT'
                                  ? 'bg-[#536E83]'
                                  : 'bg-[#FC8473]'
                            }`}
                          >
                            {row.status === 'SentForIT' ? 'Awaiting IT Setup' : row.status}
                          </span>
                        </td>
                        <td className="whitespace-nowrap px-4 py-3 text-right">
                          <div className="inline-flex gap-1.5">
                            {row.isDryRun && onDeleteDryRun && (
                              <button
                                type="button"
                                disabled={deletingId === row.handoffId}
                                onClick={() => void handleDeleteRow(row.handoffId)}
                                data-testid={`audit-delete-dryrun-${row.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-lg border border-red-200 bg-white px-2.5 py-1 text-[11px] font-bold text-red-700 hover:bg-red-50 disabled:opacity-60"
                              >
                                {deletingId === row.handoffId ? (
                                  <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                                ) : (
                                  <Trash2 className="h-3.5 w-3.5" />
                                )}
                                Delete Dry-Run
                              </button>
                            )}
                            {isOnboard && onRescheduleStartDate && (
                              <button
                                type="button"
                                onClick={() => onRescheduleStartDate(row)}
                                data-testid={`audit-reschedule-${row.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-lg border border-[#536E83]/40 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#536E83] hover:bg-[#536E83]/8"
                              >
                                <CalendarClock className="h-3.5 w-3.5" /> Change Start Date
                              </button>
                            )}
                            {row.status === 'SentForIT' && onOpenInItQueue && (
                              <button
                                type="button"
                                onClick={() => onOpenInItQueue(row)}
                                className="inline-flex items-center gap-1 rounded-lg bg-[#536E83] px-2.5 py-1 text-[11px] font-bold text-white hover:bg-[#445c6f]"
                              >
                                Complete Setup
                              </button>
                            )}
                            <button
                              type="button"
                              onClick={() => setDrawerRecord(row)}
                              className="inline-flex items-center gap-1 rounded-lg border border-gray-300 bg-white px-2.5 py-1 text-[11px] font-bold text-[#4C4256] hover:bg-gray-50"
                            >
                              <Eye className="h-3.5 w-3.5" /> View Receipt
                            </button>
                          </div>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          )}
        </div>
      </div>

      {/* View Receipt Slide-Over Drawer */}
      {activeDrawerRecord && (() => {
        const drawerRec = activeDrawerRecord;
        return (
        <div className="fixed inset-0 z-50 flex justify-end" role="dialog" aria-modal="true" data-testid="receipt-drawer">
          <div className="absolute inset-0 bg-[#1f1b24]/50 backdrop-blur-xs" onClick={() => setDrawerRecord(null)} />
          <div className="relative flex h-full w-full max-w-2xl flex-col bg-white shadow-2xl">
            <div className="flex items-center justify-between gap-3 bg-[#4C4256] px-6 py-4 text-white">
              <div className="flex items-center gap-2.5">
                <Mail className="h-5 w-5 text-[#A0DDCF]" />
                <div>
                  <h3 className="text-base font-bold">
                    {drawerRec.workflowType} Receipt — {drawerRec.employeeName}
                  </h3>
                  <p className="text-xs text-[#A0DDCF]">
                    {drawerRec.assignedEmail || 'Pending Assignment'} · Executed by{' '}
                    {drawerRec.executedByName || 'Pending'}
                  </p>
                </div>
              </div>
              <div className="flex items-center gap-2">
                {drawerRec.workflowType === 'Onboarding' && onRescheduleStartDate && (
                  <button
                    type="button"
                    onClick={() => onRescheduleStartDate(drawerRec)}
                    className="inline-flex items-center gap-1 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1.5 text-[11px] font-bold text-white hover:bg-white/20"
                  >
                    <CalendarClock className="h-3.5 w-3.5 text-[#A0DDCF]" /> Change Start Date
                  </button>
                )}
                <button
                  type="button"
                  onClick={() => setDrawerRecord(null)}
                  aria-label="Close receipt drawer"
                  className="rounded-lg p-1.5 text-white/80 hover:bg-white/10 hover:text-white"
                >
                  <X className="h-5 w-5" />
                </button>
              </div>
            </div>

            <div className="flex-1 space-y-4 overflow-y-auto bg-[#F8FAFC] p-6 text-xs">
              {drawerRec.workflowType === 'Onboarding' && drawerRec.hrData && (() => {
                const savedMobileDevices = sanitizeMobileDevices(
                  drawerRec.mobileDevices ?? drawerRec.itData?.mobileDevices,
                );
                const drawerRequestedMobile = getRequestedMobileEquipment(drawerRec.hrData);
                const drawerPersonalApps = isPersonalPhoneAppsRequested(
                  drawerRec.hrData,
                  drawerRec.installMobileApps,
                );
                const startHistory = drawerRec.startDateHistory ?? [];
                return (
                  <>
                    <div className="grid grid-cols-1 gap-3 rounded-xl border border-gray-200 bg-white p-4 sm:grid-cols-2">
                      <div>
                        <span className="flex items-center gap-1 font-bold text-[#4C4256]">
                          <ShieldCheck className="h-3.5 w-3.5 text-[#327864]" /> License Tier
                        </span>
                        <p className="mt-0.5 font-semibold text-gray-800" data-testid="drawer-license-tier-label">
                          {formatLicenseTierLabel(drawerRec.itData?.licenseBundle || 'StandardAndPhone')}
                        </p>
                      </div>
                      <div>
                        <span className="flex items-center gap-1 font-bold text-[#4C4256]">
                          <PhoneCall className="h-3.5 w-3.5 text-[#327864]" /> Teams Operator Connect
                        </span>
                        <p className="mt-0.5 font-mono text-gray-700">
                          {drawerRec.itData?.teamsPhoneNumber || 'Not Assigned'}
                        </p>
                      </div>
                      <div className="sm:col-span-2">
                        <span className="flex items-center gap-1 font-bold text-[#4C4256]">
                          <Smartphone className="h-3.5 w-3.5 text-[#536E83]" /> Personal Phone Apps &amp; Mobile Hardware
                        </span>
                        <div className="mt-1 flex flex-wrap items-center gap-2">
                          <span
                            data-testid="drawer-personal-apps-status"
                            className={`rounded-full px-2.5 py-0.5 text-[11px] font-bold ${
                              drawerPersonalApps
                                ? 'bg-teal-100 text-teal-900 ring-1 ring-teal-300/60'
                                : 'bg-gray-100 text-gray-600'
                            }`}
                          >
                            Personal Phone Apps:{' '}
                            {drawerPersonalApps ? 'Yes — Outlook, Teams & Deltek' : 'Not Requested'}
                          </span>
                          {drawerRequestedMobile.length > 0 && (
                            <span className="rounded-full bg-indigo-100 px-2.5 py-0.5 text-[11px] font-bold text-indigo-800">
                              HR Requested: {drawerRequestedMobile.join(', ')}
                            </span>
                          )}
                        </div>
                      </div>
                      <div className="sm:col-span-2">
                        <span className="flex items-center gap-1 font-bold text-[#4C4256]">
                          <Users className="h-3.5 w-3.5 text-[#327864]" /> Assigned M365 Groups &amp; Distribution Lists
                        </span>
                        <p className="mt-1 text-gray-700">
                          <strong>M365 Groups:</strong>{' '}
                          {[
                            ...(drawerRec.itData?.includeAllSiteStaff ? ['All Site Staff'] : []),
                            ...drawerRec.hrData.m365Groups,
                          ].join(', ') || 'None'}
                        </p>
                        <p className="mt-0.5 text-gray-700">
                          <strong>Distribution Lists:</strong> {drawerRec.hrData.distributionLists.join(', ') || 'None'}
                        </p>
                        <div className="mt-2 flex flex-wrap items-center gap-2">
                          <span className="text-[11px] font-bold text-[#4C4256]">
                            KEITH Engage (The KEITH Team · Internal IT):
                          </span>
                          <span
                            data-testid="drawer-keith-engage-status"
                            className={`inline-flex rounded-full px-2.5 py-0.5 text-[11px] font-bold ${
                              drawerRec.keithEngageStatus === 'Added' ||
                              drawerRec.keithEngageStatus === 'AlreadyMember'
                                ? 'bg-[#327864]/15 text-[#327864] ring-1 ring-[#327864]/30'
                                : drawerRec.keithEngageStatus === 'Warning'
                                  ? 'bg-amber-100 text-amber-900 ring-1 ring-amber-300'
                                  : 'bg-gray-100 text-gray-600'
                            }`}
                          >
                            {drawerRec.keithEngageDetail ||
                              (drawerRec.keithEngageStatus === 'Added'
                                ? 'Added & Verified ("The KEITH Team")'
                                : drawerRec.keithEngageStatus === 'AlreadyMember'
                                  ? 'Already a Member - Verified ("The KEITH Team")'
                                  : drawerRec.keithEngageStatus === 'SkippedNoLicense'
                                    ? 'Skipped (No M365 License)'
                                    : 'Not recorded (pre-automation hire)')}
                          </span>
                        </div>
                      </div>
                    </div>

                    {(drawerRec.calendarStatus || drawerRec.calendarSubject) && (() => {
                      const calBadge = formatCalendarStatusBadge(drawerRec.calendarStatus);
                      const reqCount = drawerRec.calendarRequired?.length ?? 0;
                      const optCount = drawerRec.calendarOptional?.length ?? 0;
                      return (
                        <div
                          data-testid="drawer-calendar-invite-card"
                          className="rounded-xl border border-[#327864]/30 bg-white p-4 shadow-2xs"
                        >
                          <div className="flex flex-wrap items-center justify-between gap-2">
                            <span className="flex items-center gap-1.5 font-bold text-[#4C4256]">
                              <Calendar className="h-3.5 w-3.5 text-[#327864]" />
                              1st Day Calendar Invite (IT@keithteam.com)
                            </span>
                            <span
                              className={`inline-flex rounded-full px-2.5 py-0.5 text-[10.5px] font-bold ${calBadge.className}`}
                            >
                              {calBadge.label}
                            </span>
                          </div>
                          <div className="mt-2.5 grid grid-cols-1 gap-2 text-[11.5px] sm:grid-cols-2">
                            <div className="sm:col-span-2">
                              <span className="font-semibold text-gray-500">Subject: </span>
                              <span className="font-semibold text-[#1f1b24]">
                                {drawerRec.calendarSubject || '—'}
                              </span>
                            </div>
                            <div>
                              <span className="font-semibold text-gray-500">Scheduled: </span>
                              <span className="text-gray-800">
                                {formatCalendarWindow(drawerRec.calendarStart, drawerRec.calendarEnd)}
                              </span>
                            </div>
                            <div>
                              <span className="font-semibold text-gray-500">Attendees: </span>
                              <span className="text-gray-800">
                                <strong>{reqCount}</strong> Required · <strong>{optCount}</strong> Optional
                              </span>
                            </div>
                            {drawerRec.calendarLocation && (
                              <div className="sm:col-span-2">
                                <span className="font-semibold text-gray-500">Location: </span>
                                <span className="text-gray-800">{drawerRec.calendarLocation}</span>
                              </div>
                            )}
                            {drawerRec.calendarEventId && (
                              <div className="flex flex-wrap items-center justify-between gap-2 rounded-lg bg-[#F8FAFC] px-2.5 py-1.5 sm:col-span-2">
                                <div className="min-w-0 flex-1">
                                  <span className="font-semibold text-gray-500">Graph Event ID: </span>
                                  <code className="break-all font-mono text-[10.5px] text-[#4C4256]">
                                    {drawerRec.calendarEventId}
                                  </code>
                                </div>
                                {drawerRec.calendarWebLink && (
                                  <a
                                    href={drawerRec.calendarWebLink}
                                    target="_blank"
                                    rel="noopener noreferrer"
                                    className="inline-flex shrink-0 items-center gap-1 font-bold text-[#327864] hover:underline"
                                  >
                                    Open Event <ExternalLink className="h-3 w-3" />
                                  </a>
                                )}
                              </div>
                            )}
                            {drawerRec.calendarError && (
                              <div className="rounded-lg border border-amber-300 bg-amber-50 px-2.5 py-1.5 text-[11px] text-amber-950 sm:col-span-2">
                                <strong>Calendar Note:</strong> {drawerRec.calendarError}
                              </div>
                            )}
                          </div>
                        </div>
                      );
                    })()}

                    {startHistory.length > 0 && (
                      <div
                        data-testid="drawer-start-date-history"
                        className="rounded-xl border border-amber-300/70 bg-white p-4 shadow-2xs"
                      >
                        <div className="flex items-center justify-between gap-2">
                          <span className="flex items-center gap-1.5 font-bold text-[#4C4256]">
                            <History className="h-3.5 w-3.5 text-amber-600" />
                            Start Date Change History ({startHistory.length})
                          </span>
                          <span className="rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-900">
                            Current: {drawerRec.startDate || '—'}
                          </span>
                        </div>
                        <ol className="mt-3 space-y-2 border-l-2 border-amber-300 pl-3.5">
                          {[...startHistory].reverse().map((ev, idx) => (
                            <li key={idx} className="relative text-[11.5px]">
                              <span className="absolute -left-[19px] top-1.5 h-2.5 w-2.5 rounded-full border-2 border-white bg-amber-500" />
                              <div className="flex flex-wrap items-center gap-1.5">
                                <span className="font-bold text-[#4C4256]">
                                  {ev.oldDate} &rarr; {ev.newDate}
                                </span>
                                {ev.newStartTime && (
                                  <span className="font-mono text-[10.5px] text-gray-500">
                                    ({ev.newStartTime} ET)
                                  </span>
                                )}
                                {ev.calendarUpdated && (
                                  <span className="rounded-full bg-[#327864]/15 px-2 py-0.5 text-[10px] font-bold text-[#327864]">
                                    Outlook Moved
                                  </span>
                                )}
                              </div>
                              {ev.reason && (
                                <p className="mt-0.5 text-gray-700">
                                  <strong>Reason:</strong> {ev.reason}
                                </p>
                              )}
                              <p className="mt-0.5 text-[10.5px] text-gray-500">
                                Changed by <strong>{ev.changedBy}</strong>
                                {ev.changedByRole ? ` (${ev.changedByRole})` : ''} · {formatStamp(ev.changedAt)}
                              </p>
                            </li>
                          ))}
                        </ol>
                      </div>
                    )}

                    {savedMobileDevices.length > 0 && (
                      <div
                        data-testid="drawer-mobile-devices-table"
                        className="overflow-hidden rounded-xl border border-[#536E83]/30 bg-white shadow-2xs"
                      >
                        <div className="flex items-center justify-between bg-[#536E83] px-4 py-2 text-white">
                          <span className="flex items-center gap-1.5 font-bold">
                            <Smartphone className="h-3.5 w-3.5 text-[#A0DDCF]" />
                            Mobile / Cellular Device Assets ({savedMobileDevices.length})
                          </span>
                        </div>
                        <div className="overflow-x-auto">
                          <table className="w-full text-left text-[11px]">
                            <thead className="border-b border-gray-200 bg-[#F8FAFC] font-bold uppercase text-[#4C4256]">
                              <tr>
                                <th className="px-3 py-2">Type</th>
                                <th className="px-3 py-2">Phone Number</th>
                                <th className="px-3 py-2">SIM Number</th>
                                <th className="px-3 py-2">IMEI</th>
                                <th className="px-3 py-2">Manufacturer</th>
                                <th className="px-3 py-2">Model</th>
                              </tr>
                            </thead>
                            <tbody className="divide-y divide-gray-100">
                              {savedMobileDevices.map((dev, idx) => (
                                <tr key={idx}>
                                  <td className="px-3 py-2 font-semibold text-[#4C4256]">{dev.deviceType}</td>
                                  <td className="px-3 py-2 font-mono text-gray-700">{dev.phoneNumber || '—'}</td>
                                  <td className="px-3 py-2 font-mono text-gray-700">{dev.simNumber || '—'}</td>
                                  <td className="px-3 py-2 font-mono text-gray-700">{dev.imei || '—'}</td>
                                  <td className="px-3 py-2 text-gray-700">{dev.manufacturer || '—'}</td>
                                  <td className="px-3 py-2 text-gray-700">{dev.model || '—'}</td>
                                </tr>
                              ))}
                            </tbody>
                          </table>
                        </div>
                      </div>
                    )}
                  </>
                );
              })()}

              {drawerRec.dqEmailHtml && (
                <div>
                  <p className="mb-1.5 font-bold uppercase tracking-wide text-[#4C4256]">
                    Dynamic Quest Branded Report Email
                  </p>
                  <div
                    className="overflow-hidden rounded-xl border border-gray-200 bg-white shadow-sm"
                    dangerouslySetInnerHTML={{ __html: drawerRec.dqEmailHtml }}
                  />
                </div>
              )}

              {drawerRec.executionLog && drawerRec.executionLog.length > 0 && (
                <div>
                  <p className="mb-1.5 font-bold uppercase tracking-wide text-[#4C4256]">
                    Execution Audit Log
                  </p>
                  <ul className="space-y-1 rounded-xl border border-gray-200 bg-white p-4 font-mono text-[11px] text-[#1f1b24]">
                    {drawerRec.executionLog.map((line, i) => (
                      <li key={i}>{line}</li>
                    ))}
                  </ul>
                </div>
              )}
            </div>
          </div>
        </div>
        );
      })()}
    </div>
  );
}
