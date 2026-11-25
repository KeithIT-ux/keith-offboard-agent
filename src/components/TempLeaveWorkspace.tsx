import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Calendar,
  CheckCircle2,
  CircleAlert,
  Clock,
  FlaskConical,
  KeyRound,
  LoaderCircle,
  Lock,
  Mail,
  RefreshCw,
  RotateCcw,
  Search,
  ShieldAlert,
  ShieldCheck,
  Unlock,
  X,
} from 'lucide-react';
import type { PortalRole, PortalUser } from '../types/portal';
import type { LifecycleDirectoryUser } from './ProfileChangeWorkspace';

interface LeaveRecord {
  leaveId: string;
  alias: string;
  samAccountName?: string;
  employeeName: string;
  email: string;
  title?: string;
  department?: string;
  office?: string;
  status: 'Active' | 'Returned';
  activatedAt: string;
  activatedByName?: string;
  activatedByEmail?: string;
  scheduledReturnAt?: string;
  reasonNotes?: string;
  oooEnabledByTool?: boolean;
  returnedAt?: string | null;
  returnedByEmail?: string | null;
}

interface ScheduledLeaveJob {
  jobId: string;
  action: 'Activate' | 'Restore';
  employeeName: string;
  employeeAlias: string;
  employeeEmail: string;
  summary: string;
  scheduledForUtc: string;
  status: string;
}

interface LifecycleJobStage {
  id: string;
  label: string;
  status: 'pending' | 'running' | 'completed' | 'error';
  detail: string;
}

interface LifecycleJobStatus {
  jobId: string;
  workflowType: string;
  action?: string;
  isDryRun?: boolean;
  state: 'Running' | 'Completed' | 'Failed';
  percent: number;
  employeeName: string;
  email: string;
  error?: string | null;
  stages: LifecycleJobStage[];
  logs: string[];
}

export interface TempLeaveWorkspaceProps {
  currentUser: PortalUser;
  effectiveRole: PortalRole;
  directory: LifecycleDirectoryUser[];
  runMode: 'DryRun' | 'LiveWebhook';
  onActiveCountChange?: (count: number) => void;
  onCompleted?: () => void;
}

export default function TempLeaveWorkspace({
  currentUser,
  effectiveRole,
  directory,
  runMode,
  onActiveCountChange,
  onCompleted,
}: TempLeaveWorkspaceProps) {
  const isDryRun = effectiveRole === 'IT' && runMode === 'DryRun';
  const isIt = effectiveRole === 'IT';

  const [records, setRecords] = useState<LeaveRecord[]>([]);
  const [scheduled, setScheduled] = useState<ScheduledLeaveJob[]>([]);
  const [loading, setLoading] = useState(false);

  // Employee selection & vault seeding
  const [empQuery, setEmpQuery] = useState('');
  const [empOpen, setEmpOpen] = useState(false);
  const [selectedEmp, setSelectedEmp] = useState<LifecycleDirectoryUser | null>(null);
  const [seededAliases, setSeededAliases] = useState<Record<string, boolean>>({});
  const [seedPassword, setSeedPassword] = useState('');
  const [seeding, setSeeding] = useState(false);
  const [seedFeedback, setSeedFeedback] = useState<{ ok: boolean; msg: string } | null>(null);

  // Leave options
  const [executionMode, setExecutionMode] = useState<'Immediate' | 'Scheduled'>('Immediate');
  const [schedStartDate, setSchedStartDate] = useState(() => new Date().toISOString().slice(0, 10));
  const [schedStartTime, setSchedStartTime] = useState('17:00');
  const [enableAutoReturn, setEnableAutoReturn] = useState(false);
  const [returnDate, setReturnDate] = useState('');
  const [returnTime, setReturnTime] = useState('07:30');
  const [setAutoReply, setSetAutoReply] = useState(false);
  const [autoReplyMessage, setAutoReplyMessage] = useState(
    'Thank you for your email. I am currently on temporary leave and will have limited access to email. For immediate assistance, please contact KEITH at 954-788-3400.',
  );
  const [notes, setNotes] = useState('');

  // Action & Live Job state
  const [submitting, setSubmitting] = useState(false);
  const [confirmRestoreAlias, setConfirmRestoreAlias] = useState<string | null>(null);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);
  const [infoBanner, setInfoBanner] = useState<string | null>(null);
  const [activeJob, setActiveJob] = useState<LifecycleJobStatus | null>(null);
  const [elapsedSec, setElapsedSec] = useState(0);
  const pollRef = useRef<number | null>(null);
  const tickRef = useRef<number | null>(null);

  const authHeaders = useMemo(
    () => ({
      'Content-Type': 'application/json',
      'x-keith-user-email': currentUser.email,
      'x-keith-user-role': effectiveRole,
    }),
    [currentUser.email, effectiveRole],
  );

  const loadLeaveState = useCallback(async () => {
    setLoading(true);
    try {
      const resp = await fetch('/api/temp-leave/records', { headers: authHeaders });
      if (resp.ok) {
        const data = (await resp.json()) as {
          ok?: boolean;
          records?: LeaveRecord[];
          scheduled?: ScheduledLeaveJob[];
        };
        if (data.ok) {
          const recs = Array.isArray(data.records) ? data.records : [];
          setRecords(recs);
          setScheduled(Array.isArray(data.scheduled) ? data.scheduled : []);
          onActiveCountChange?.(recs.filter((r) => r.status === 'Active').length);
        }
      }
    } catch {
      // Offline tolerance
    } finally {
      setLoading(false);
    }
  }, [authHeaders, onActiveCountChange]);

  useEffect(() => {
    void loadLeaveState();
  }, [loadLeaveState]);

  const stopPolling = useCallback(() => {
    if (pollRef.current !== null) {
      window.clearInterval(pollRef.current);
      pollRef.current = null;
    }
    if (tickRef.current !== null) {
      window.clearInterval(tickRef.current);
      tickRef.current = null;
    }
  }, []);

  useEffect(() => () => stopPolling(), [stopPolling]);

  const startPollingJob = useCallback(
    (jobId: string) => {
      stopPolling();
      const started = Date.now();
      setElapsedSec(0);
      tickRef.current = window.setInterval(() => {
        setElapsedSec((Date.now() - started) / 1000);
      }, 250);

      const pollOnce = async () => {
        try {
          const resp = await fetch(
            `/api/lifecycle/job-status?jobId=${encodeURIComponent(jobId)}`,
            { headers: authHeaders },
          );
          if (!resp.ok) return;
          const data = (await resp.json()) as { ok?: boolean; job?: LifecycleJobStatus };
          if (data.ok && data.job) {
            setActiveJob(data.job);
            if (data.job.state === 'Completed' || data.job.state === 'Failed') {
              stopPolling();
              void loadLeaveState();
              if (data.job.state === 'Completed') {
                onCompleted?.();
              }
            }
          }
        } catch {
          // Retry next tick
        }
      };

      void pollOnce();
      pollRef.current = window.setInterval(() => void pollOnce(), 2000);
    },
    [authHeaders, loadLeaveState, onCompleted, stopPolling],
  );

  const activeLeaves = useMemo(() => records.filter((r) => r.status === 'Active'), [records]);

  const filteredDirectory = useMemo(() => {
    const q = empQuery.trim().toLowerCase();
    if (!q) return directory.slice(0, 15);
    return directory
      .filter(
        (u) =>
          (u.displayName || u.name).toLowerCase().includes(q) ||
          u.email.toLowerCase().includes(q) ||
          (u.department || '').toLowerCase().includes(q),
      )
      .slice(0, 15);
  }, [directory, empQuery]);

  const isSelectedVaulted = Boolean(
    selectedEmp && (selectedEmp.hasVaultedPassword || seededAliases[selectedEmp.alias]),
  );

  const handleSeedVault = async () => {
    if (!selectedEmp || !seedPassword.trim()) return;
    setSeeding(true);
    setSeedFeedback(null);
    try {
      const resp = await fetch('/api/temp-leave/seed-vault', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({
          employeeAlias: selectedEmp.alias,
          samAccountName: selectedEmp.samAccountName || selectedEmp.alias,
          currentPassword: seedPassword,
        }),
      });
      const data = (await resp.json()) as { ok?: boolean; error?: string };
      if (!resp.ok || !data.ok) {
        throw new Error(data.error || 'AD credential validation failed.');
      }
      setSeededAliases((prev) => ({ ...prev, [selectedEmp.alias]: true }));
      setSeedPassword('');
      setSeedFeedback({
        ok: true,
        msg: 'Verified against Active Directory and DPAPI-encrypted on KEITH-DC01.',
      });
      onCompleted?.();
    } catch (err) {
      setSeedFeedback({
        ok: false,
        msg: err instanceof Error ? err.message : 'Vault seeding failed.',
      });
    } finally {
      setSeeding(false);
    }
  };

  const handleActivateLeave = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!selectedEmp) return;
    setSubmitting(true);
    setErrorMsg(null);
    setInfoBanner(null);

    let scheduledStartUtc = '';
    if (!isDryRun && executionMode === 'Scheduled') {
      const d = new Date(`${schedStartDate}T${schedStartTime || '17:00'}:00`);
      if (Number.isNaN(d.getTime())) {
        setErrorMsg('Please select a valid scheduled start date and time.');
        setSubmitting(false);
        return;
      }
      scheduledStartUtc = d.toISOString();
    }

    let scheduledReturnAt = '';
    if (enableAutoReturn && returnDate) {
      const r = new Date(`${returnDate}T${returnTime || '07:30'}:00`);
      if (Number.isNaN(r.getTime())) {
        setErrorMsg('Please select a valid scheduled return date and time.');
        setSubmitting(false);
        return;
      }
      scheduledReturnAt = r.toISOString();
    }

    try {
      const resp = await fetch('/api/temp-leave/activate', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({
          employeeName: selectedEmp.displayName || selectedEmp.name,
          employeeAlias: selectedEmp.alias,
          samAccountName: selectedEmp.samAccountName || selectedEmp.alias,
          employeeEmail: selectedEmp.email,
          currentPassword: !isSelectedVaulted && isIt ? seedPassword : '',
          executionMode: isDryRun ? 'Immediate' : executionMode,
          scheduledStartUtc,
          scheduledReturnAt,
          setAutoReply,
          autoReplyMessage,
          notes,
          isDryRun,
          submittedByName: currentUser.displayName,
          submittedByEmail: currentUser.email,
        }),
      });
      const data = (await resp.json()) as {
        ok?: boolean;
        scheduled?: boolean;
        jobId?: string;
        error?: string;
      };
      if (!resp.ok || !data.ok) {
        throw new Error(data.error || `Request failed (HTTP ${resp.status})`);
      }

      if (data.scheduled && data.jobId) {
        setInfoBanner(
          `Scheduled Temporary Leave freeze (${data.jobId}) for ${selectedEmp.displayName || selectedEmp.name}.`,
        );
        void loadLeaveState();
      } else if (data.jobId) {
        startPollingJob(data.jobId);
      }
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : 'Unable to activate Temporary Leave.');
    } finally {
      setSubmitting(false);
    }
  };

  const handleRestoreNow = async (rec: LeaveRecord) => {
    setErrorMsg(null);
    setInfoBanner(null);
    setConfirmRestoreAlias(null);
    try {
      const resp = await fetch('/api/temp-leave/restore', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({
          employeeName: rec.employeeName,
          employeeAlias: rec.alias,
          employeeEmail: rec.email,
          isEarlyReturn: true,
          isDryRun,
          submittedByName: currentUser.displayName,
          submittedByEmail: currentUser.email,
        }),
      });
      const data = (await resp.json()) as { ok?: boolean; jobId?: string; error?: string };
      if (!resp.ok || !data.ok) {
        throw new Error(data.error || 'Failed to dispatch Restore job.');
      }
      if (data.jobId) {
        startPollingJob(data.jobId);
      }
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : 'Unable to restore access.');
    }
  };

  const handleCancelScheduled = async (jobId: string) => {
    try {
      await fetch('/api/lifecycle/cancel-scheduled', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({ jobId }),
      });
      void loadLeaveState();
    } catch {
      // Ignore
    }
  };

  return (
    <div className="mx-auto max-w-[1440px] space-y-6 px-6 py-6">
      {/* Header */}
      <div className="flex flex-wrap items-center justify-between gap-4 rounded-2xl border border-gray-200 bg-white px-6 py-5 shadow-2xs">
        <div className="flex items-start gap-3.5">
          <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-[#4C4256]/12 text-[#4C4256]">
            <Lock className="h-5 w-5" />
          </div>
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <h2 className="text-lg font-bold text-[#4C4256]">
                Temporary Leave — Access Freeze & Original Password Restore
              </h2>
              {isDryRun && (
                <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2.5 py-0.5 text-xs font-bold text-[#536E83]">
                  <FlaskConical className="h-3.5 w-3.5" /> Dry-Run Simulation Mode
                </span>
              )}
            </div>
            <p className="mt-0.5 text-sm text-gray-500">
              Signs employees out of Microsoft 365, locks AD & M365 passwords while keeping email/licenses intact,
              and restores their exact original password on schedule or with 1-click Early Return.
            </p>
          </div>
        </div>
        <button
          type="button"
          onClick={() => void loadLeaveState()}
          className="inline-flex items-center gap-1.5 rounded-lg border border-gray-200 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
          Refresh Status
        </button>
      </div>

      {/* TOP SECTION: Active Frozen Employees (1-Click Early Return) */}
      <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
        <div className="mb-3 flex items-center justify-between">
          <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
            <ShieldAlert className="h-4 w-4 text-[#FC8473]" />
            Currently On Temporary Leave ({activeLeaves.length})
          </div>
          <span className="text-xs text-gray-400">
            Accounts stay Enabled for mail & licensing; passwords locked & sessions revoked.
          </span>
        </div>

        {activeLeaves.length === 0 ? (
          <div className="rounded-xl border border-dashed border-gray-200 bg-[#F8FAFC] p-6 text-center text-xs text-gray-500">
            No employees are currently on an active Temporary Leave access freeze.
          </div>
        ) : (
          <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
            {activeLeaves.map((rec) => (
              <div
                key={rec.leaveId}
                className="flex flex-col justify-between gap-3 rounded-xl border border-[#FC8473]/40 bg-[#FC8473]/5 p-4"
              >
                <div className="flex items-start justify-between gap-3">
                  <div>
                    <div className="flex items-center gap-2">
                      <span className="text-sm font-bold text-[#4C4256]">{rec.employeeName}</span>
                      <span className="rounded-full bg-[#FC8473] px-2 py-0.5 text-[10px] font-bold uppercase text-white">
                        Access Frozen
                      </span>
                    </div>
                    <div className="mt-0.5 font-mono text-xs text-gray-500">{rec.email}</div>
                    <div className="mt-1 text-xs text-gray-600">
                      {rec.title || 'Staff'} · {rec.department || 'KEITH'}
                    </div>
                    <div className="mt-2 space-y-0.5 text-[11px] text-gray-500">
                      <div>
                        Frozen: <span className="font-semibold text-[#4C4256]">{new Date(rec.activatedAt).toLocaleString()}</span> by {rec.activatedByName || rec.activatedByEmail}
                      </div>
                      <div>
                        Scheduled Return:{' '}
                        <span className="font-semibold text-[#327864]">
                          {rec.scheduledReturnAt
                            ? new Date(rec.scheduledReturnAt).toLocaleString()
                            : 'Manual / Early Return'}
                        </span>
                      </div>
                    </div>
                  </div>
                </div>

                {confirmRestoreAlias === rec.alias ? (
                  <div className="flex items-center justify-between gap-2 rounded-lg border border-[#327864]/40 bg-white p-2.5 text-xs">
                    <span className="font-semibold text-[#4C4256]">
                      Restore original AD & M365 password now?
                    </span>
                    <div className="flex gap-1.5">
                      <button
                        type="button"
                        onClick={() => void handleRestoreNow(rec)}
                        className="rounded-lg bg-[#327864] px-3 py-1.5 font-bold text-white hover:bg-[#276050]"
                      >
                        Yes, Restore
                      </button>
                      <button
                        type="button"
                        onClick={() => setConfirmRestoreAlias(null)}
                        className="rounded-lg border border-gray-300 px-2.5 py-1.5 font-semibold text-gray-600"
                      >
                        Cancel
                      </button>
                    </div>
                  </div>
                ) : (
                  <button
                    type="button"
                    onClick={() => setConfirmRestoreAlias(rec.alias)}
                    className="inline-flex w-full items-center justify-center gap-2 rounded-xl bg-[#327864] px-4 py-2.5 text-xs font-bold text-white shadow-2xs hover:bg-[#276050]"
                  >
                    <RotateCcw className="h-3.5 w-3.5" />
                    Restore Access Now (Early Return — Original Password)
                  </button>
                )}
              </div>
            ))}
          </div>
        )}
      </div>

      {/* BOTTOM 2-COLUMN SECTION: Place Employee on Leave + Live Progress */}
      <div className="grid grid-cols-1 gap-6 lg:grid-cols-12">
        <form onSubmit={handleActivateLeave} className="space-y-5 lg:col-span-7">
          <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
            <div className="mb-4 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
              Place Employee on Temporary Leave
            </div>

            {/* Live M365 Picker */}
            <div className="relative">
              <Search className="pointer-events-none absolute left-3 top-2.5 h-4 w-4 text-gray-400" />
              <input
                type="text"
                value={empQuery}
                onFocus={() => setEmpOpen(true)}
                onChange={(e) => {
                  setEmpQuery(e.target.value);
                  setEmpOpen(true);
                }}
                placeholder="Search KEITH employee by name or email..."
                className="w-full rounded-xl border border-gray-300 py-2 pl-9 pr-9 text-sm focus:border-[#327864] focus:outline-none"
              />
              {empQuery && (
                <button
                  type="button"
                  onClick={() => {
                    setEmpQuery('');
                    setSelectedEmp(null);
                    setSeedFeedback(null);
                  }}
                  className="absolute right-2.5 top-2.5 text-gray-400 hover:text-gray-600"
                >
                  <X className="h-4 w-4" />
                </button>
              )}
              {empOpen && filteredDirectory.length > 0 && (
                <div className="absolute z-20 mt-1 max-h-60 w-full overflow-y-auto rounded-xl border border-gray-200 bg-white py-1 shadow-lg">
                  {filteredDirectory.map((u) => {
                    const vaulted = Boolean(u.hasVaultedPassword || seededAliases[u.alias]);
                    return (
                      <button
                        key={u.alias}
                        type="button"
                        onClick={() => {
                          setSelectedEmp(u);
                          setEmpQuery(`${u.displayName || u.name} (${u.email})`);
                          setEmpOpen(false);
                          setSeedFeedback(null);
                          setErrorMsg(null);
                        }}
                        className="flex w-full items-center justify-between px-3.5 py-2 text-left text-xs hover:bg-[#327864]/8"
                      >
                        <div>
                          <div className="font-bold text-[#4C4256]">{u.displayName || u.name}</div>
                          <div className="text-gray-500">{u.email}</div>
                        </div>
                        <span
                          className={`rounded-full px-2 py-0.5 text-[10px] font-bold ${
                            vaulted
                              ? 'bg-[#A0DDCF]/60 text-[#327864]'
                              : 'bg-amber-100 text-amber-800'
                          }`}
                        >
                          {vaulted ? 'Vault Ready' : 'Needs IT Vault Seed'}
                        </span>
                      </button>
                    );
                  })}
                </div>
              )}
            </div>

            {/* Vault Status Card */}
            {selectedEmp && (
              <div
                className={`mt-4 rounded-xl border p-3.5 text-xs ${
                  isSelectedVaulted
                    ? 'border-[#327864]/30 bg-[#327864]/5'
                    : 'border-amber-300 bg-amber-50'
                }`}
              >
                <div className="flex items-center gap-2 font-bold">
                  {isSelectedVaulted ? (
                    <>
                      <ShieldCheck className="h-4 w-4 text-[#327864]" />
                      <span className="text-[#327864]">
                        Original Password Encrypted in KEITH-DC01 DPAPI Vault — Ready for Instant Freeze & Restore
                      </span>
                    </>
                  ) : (
                    <>
                      <KeyRound className="h-4 w-4 text-amber-700" />
                      <span className="text-amber-900">
                        Pre-Portal Account: Original Password Not Yet Seeded in DPAPI Vault
                      </span>
                    </>
                  )}
                </div>

                {!isSelectedVaulted && isIt && (
                  <div className="mt-3 space-y-2">
                    <p className="text-amber-800">
                      Enter their current password once below. KEITH-DC01 will verify it live against Active
                      Directory before encrypting it with DPAPI so 1-click return restores their exact password.
                    </p>
                    <div className="flex gap-2">
                      <input
                        type="password"
                        value={seedPassword}
                        onChange={(e) => setSeedPassword(e.target.value)}
                        placeholder="Current AD password (verified before vaulting)"
                        className="flex-1 rounded-lg border border-amber-300 bg-white px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                      />
                      <button
                        type="button"
                        disabled={seeding || !seedPassword.trim()}
                        onClick={() => void handleSeedVault()}
                        className="inline-flex items-center gap-1.5 rounded-lg bg-[#4C4256] px-3 py-1.5 text-xs font-bold text-white hover:bg-[#3b3344] disabled:opacity-45"
                      >
                        {seeding ? <LoaderCircle className="h-3.5 w-3.5 animate-spin" /> : <KeyRound className="h-3.5 w-3.5" />}
                        Verify & Vault
                      </button>
                    </div>
                  </div>
                )}

                {!isSelectedVaulted && !isIt && (
                  <p className="mt-1.5 text-amber-800">
                    Because this employee was onboarded before the portal vault existed, please ask IT to
                    seed their encrypted password once before initiating Temporary Leave.
                  </p>
                )}

                {seedFeedback && (
                  <div
                    className={`mt-2 font-semibold ${
                      seedFeedback.ok ? 'text-[#327864]' : 'text-[#b42318]'
                    }`}
                  >
                    {seedFeedback.msg}
                  </div>
                )}
              </div>
            )}

            {/* Timing Controls */}
            <div className="mt-4 grid grid-cols-1 gap-4 sm:grid-cols-2">
              <div>
                <label className="mb-1.5 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                  <Clock className="h-3.5 w-3.5 text-[#327864]" />
                  Leave Start Timing
                </label>
                <div className="flex gap-2">
                  <button
                    type="button"
                    onClick={() => setExecutionMode('Immediate')}
                    className={`flex-1 rounded-xl border px-3 py-2 text-xs font-bold ${
                      executionMode === 'Immediate'
                        ? 'border-[#FC8473] bg-[#FC8473] text-white'
                        : 'border-gray-300 bg-white text-[#4C4256]'
                    }`}
                  >
                    Freeze Now
                  </button>
                  <button
                    type="button"
                    onClick={() => setExecutionMode('Scheduled')}
                    className={`flex-1 rounded-xl border px-3 py-2 text-xs font-bold ${
                      executionMode === 'Scheduled'
                        ? 'border-[#4C4256] bg-[#4C4256] text-white'
                        : 'border-gray-300 bg-white text-[#4C4256]'
                    }`}
                  >
                    Schedule Start
                  </button>
                </div>
                {executionMode === 'Scheduled' && (
                  <div className="mt-2 flex gap-2">
                    <input
                      type="date"
                      value={schedStartDate}
                      onChange={(e) => setSchedStartDate(e.target.value)}
                      className="flex-1 rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs"
                    />
                    <input
                      type="time"
                      value={schedStartTime}
                      onChange={(e) => setSchedStartTime(e.target.value)}
                      className="rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs"
                    />
                  </div>
                )}
              </div>

              <div>
                <label className="mb-1.5 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                  <Calendar className="h-3.5 w-3.5 text-[#327864]" />
                  Scheduled Auto-Return (Optional)
                </label>
                <label className="flex cursor-pointer items-center gap-2 rounded-xl border border-gray-200 bg-[#F8FAFC] px-3 py-2 text-xs font-semibold text-[#4C4256]">
                  <input
                    type="checkbox"
                    checked={enableAutoReturn}
                    onChange={(e) => setEnableAutoReturn(e.target.checked)}
                    className="h-4 w-4 accent-[#327864]"
                  />
                  Automatically restore original password on return date
                </label>
                {enableAutoReturn && (
                  <div className="mt-2 flex gap-2">
                    <input
                      type="date"
                      value={returnDate}
                      onChange={(e) => setReturnDate(e.target.value)}
                      className="flex-1 rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs"
                    />
                    <input
                      type="time"
                      value={returnTime}
                      onChange={(e) => setReturnTime(e.target.value)}
                      className="rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs"
                    />
                  </div>
                )}
              </div>
            </div>

            {/* Optional Auto-Reply */}
            <div className="mt-4 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3.5">
              <label className="flex cursor-pointer items-center gap-2 text-xs font-bold text-[#4C4256]">
                <input
                  type="checkbox"
                  checked={setAutoReply}
                  onChange={(e) => setSetAutoReply(e.target.checked)}
                  className="h-4 w-4 accent-[#327864]"
                />
                <Mail className="h-3.5 w-3.5 text-[#327864]" />
                Set Exchange Out-of-Office Auto-Reply (Auto-Cleared on Return)
              </label>
              {setAutoReply && (
                <textarea
                  rows={3}
                  value={autoReplyMessage}
                  onChange={(e) => setAutoReplyMessage(e.target.value)}
                  className="mt-2.5 w-full rounded-xl border border-gray-300 bg-white px-3 py-2 text-xs focus:border-[#327864] focus:outline-none"
                />
              )}
            </div>

            <div className="mt-4">
              <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                Internal Leave Notes (Optional)
              </label>
              <input
                type="text"
                value={notes}
                onChange={(e) => setNotes(e.target.value)}
                placeholder="e.g. Approved medical/personal leave — HR notified"
                className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
              />
            </div>
          </div>

          {errorMsg && (
            <div className="flex items-start gap-2 rounded-xl border border-[#FC8473] bg-[#FC8473]/10 p-3.5 text-sm text-[#b42318]">
              <CircleAlert className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{errorMsg}</span>
            </div>
          )}

          {infoBanner && (
            <div className="flex items-start gap-2 rounded-xl border border-[#327864] bg-[#327864]/10 p-3.5 text-sm font-semibold text-[#327864]">
              <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{infoBanner}</span>
            </div>
          )}

          <button
            type="submit"
            disabled={!selectedEmp || submitting || (!isSelectedVaulted && !(isIt && seedPassword.trim()))}
            className={`inline-flex w-full items-center justify-center gap-2 rounded-xl px-5 py-3 text-sm font-bold text-white shadow-sm transition disabled:cursor-not-allowed disabled:opacity-45 ${
              isDryRun
                ? 'bg-[#536E83] hover:bg-[#445c6e]'
                : executionMode === 'Scheduled'
                  ? 'bg-[#4C4256] hover:bg-[#3b3344]'
                  : 'bg-[#FC8473] hover:bg-[#e56d5c]'
            }`}
          >
            {submitting ? <LoaderCircle className="h-4 w-4 animate-spin" /> : <Lock className="h-4 w-4" />}
            {isDryRun
              ? 'Run Dry-Run Temp Leave Simulation'
              : executionMode === 'Scheduled'
                ? 'Schedule Temporary Leave Access Freeze'
                : 'Sign Out M365 & Freeze Access Now'}
          </button>
        </form>

        {/* RIGHT COLUMN: Live Stage Verification & Scheduled Leave Actions */}
        <div className="space-y-5 lg:col-span-5">
          {activeJob ? (
            <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
              <div className="mb-3 flex items-center justify-between">
                <div>
                  <div className="flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                    {activeJob.action === 'Restore' ? (
                      <Unlock className="h-4 w-4 text-[#327864]" />
                    ) : (
                      <Lock className="h-4 w-4 text-[#FC8473]" />
                    )}
                    Temp Leave [{activeJob.action || 'Job'}] · {activeJob.jobId}
                  </div>
                  <div className="text-xs text-gray-500">
                    {activeJob.employeeName} · {elapsedSec.toFixed(1)}s elapsed
                  </div>
                </div>
                <span
                  className={`rounded-full px-2.5 py-0.5 text-xs font-bold ${
                    activeJob.state === 'Completed'
                      ? 'bg-[#327864] text-white'
                      : activeJob.state === 'Failed'
                        ? 'bg-[#FC8473] text-white'
                        : 'bg-[#536E83] text-white'
                  }`}
                >
                  {activeJob.state} ({activeJob.percent}%)
                </span>
              </div>

              <div className="mb-4 h-2 w-full overflow-hidden rounded-full bg-gray-100">
                <div
                  className={`h-full transition-all duration-500 ${
                    activeJob.state === 'Failed' ? 'bg-[#FC8473]' : 'bg-[#327864]'
                  }`}
                  style={{ width: `${Math.min(100, Math.max(5, activeJob.percent))}%` }}
                />
              </div>

              <div className="space-y-2">
                {activeJob.stages.map((st) => (
                  <div
                    key={st.id}
                    className={`flex items-start gap-2.5 rounded-xl border p-2.5 text-xs ${
                      st.status === 'completed'
                        ? 'border-[#327864]/30 bg-[#327864]/5'
                        : st.status === 'running'
                          ? 'border-[#536E83]/40 bg-[#536E83]/5'
                          : st.status === 'error'
                            ? 'border-[#FC8473] bg-[#FC8473]/10'
                            : 'border-gray-100 bg-gray-50'
                    }`}
                  >
                    {st.status === 'completed' ? (
                      <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-[#327864]" />
                    ) : st.status === 'running' ? (
                      <LoaderCircle className="mt-0.5 h-4 w-4 shrink-0 animate-spin text-[#536E83]" />
                    ) : st.status === 'error' ? (
                      <CircleAlert className="mt-0.5 h-4 w-4 shrink-0 text-[#FC8473]" />
                    ) : (
                      <Clock className="mt-0.5 h-4 w-4 shrink-0 text-gray-300" />
                    )}
                    <div className="min-w-0 flex-1">
                      <div className="font-bold text-[#4C4256]">{st.label}</div>
                      <div className="text-gray-600">{st.detail}</div>
                    </div>
                  </div>
                ))}
              </div>

              {activeJob.logs && activeJob.logs.length > 0 && (
                <div className="mt-3 max-h-40 overflow-y-auto rounded-xl bg-[#1f1b24] p-3 font-mono text-[11px] text-[#A0DDCF]">
                  {activeJob.logs.map((line, i) => (
                    <div key={i}>{line}</div>
                  ))}
                </div>
              )}
            </div>
          ) : (
            <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
              <div className="mb-2 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                How Temporary Leave Protection Works
              </div>
              <ol className="list-decimal space-y-2 pl-4 text-xs text-gray-600">
                <li>
                  <strong className="text-[#4C4256]">DPAPI Vault Verification:</strong> Original password stays
                  hardware-bound encrypted on <code className="text-[#327864]">KEITH-DC01</code> (never in plaintext).
                </li>
                <li>
                  <strong className="text-[#4C4256]">AD + M365 Lock:</strong> Resets AD to a random 24-character lock
                  string and verifies Microsoft 365 Password Hash Sync via <code className="text-[#327864]">Event ID 657</code>.
                </li>
                <li>
                  <strong className="text-[#4C4256]">Instant Logout:</strong> Revokes all M365 refresh tokens across
                  Outlook, Teams, OneDrive, browsers, and mobile apps while keeping mail and licenses intact.
                </li>
                <li>
                  <strong className="text-[#4C4256]">1-Click Return:</strong> Scheduled return or Early Return
                  restores the exact original password, verifies live AD login + Event 657, and notifies IT & Teams.
                </li>
              </ol>
            </div>
          )}

          {/* Scheduled Leave Starts & Auto-Returns */}
          {scheduled.length > 0 && (
            <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
              <div className="mb-3 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                Scheduled Temp Leave Actions ({scheduled.length})
              </div>
              <div className="space-y-2.5">
                {scheduled.map((sj) => (
                  <div
                    key={sj.jobId}
                    className="flex items-center justify-between gap-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3 text-xs"
                  >
                    <div className="min-w-0">
                      <div className="flex items-center gap-1.5">
                        <span className="truncate font-bold text-[#4C4256]">{sj.employeeName}</span>
                        <span
                          className={`rounded px-1.5 py-0.5 text-[10px] font-bold ${
                            sj.action === 'Restore'
                              ? 'bg-[#A0DDCF]/60 text-[#327864]'
                              : 'bg-[#FC8473]/20 text-[#b42318]'
                          }`}
                        >
                          {sj.action === 'Restore' ? 'Auto-Return' : 'Scheduled Freeze'}
                        </span>
                      </div>
                      <div className="mt-0.5 text-[11px] text-gray-500">
                        {new Date(sj.scheduledForUtc).toLocaleString()}
                      </div>
                    </div>
                    <button
                      type="button"
                      onClick={() => void handleCancelScheduled(sj.jobId)}
                      className="rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 font-semibold text-gray-600 hover:bg-gray-100"
                    >
                      Cancel
                    </button>
                  </div>
                ))}
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}