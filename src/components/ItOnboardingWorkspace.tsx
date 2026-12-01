/**
 * ItOnboardingWorkspace.tsx
 * ---------------------------------------------------------------------------
 * Part 2 of the 1-Form, 2-Part KEITH Onboarding Workflow (IT Admin Only).
 *  - 4-card Live Operations Pulse Ribbon (Awaiting IT Setup, Upcoming 1st Days,
 *    M365 License Pool, clickable No-MFA PC Staging)
 *  - Pending HR Handoffs Queue table (with polished empty state + "+ Create
 *    New Hire Request" CTA when 0 items are waiting; Direct IT Entry removed)
 *  - On clicking "Complete IT Setup" (or deep-link ?tab=it-queue&handoffId=...):
 *    Part 2 Provisioning workspace with "← Back to Pending Queue" header button
 *    and sticky right-hand Live Summary & Branded Email Preview rail.
 * ---------------------------------------------------------------------------
 */

import { useEffect, useId, useMemo, useRef, useState } from 'react';
import { ONBOARD_DRIVE_ACCESS_OPTIONS } from '../types/portal';
import {
  AlertTriangle,
  ArrowLeft,
  ArrowRight,
  Award,
  Building2,
  Calendar,
  CalendarClock,
  CalendarPlus,
  Check,
  CircleCheck,
  CircleX,
  ClipboardCopy,
  Clock,
  FlaskConical,
  KeyRound,
  Layers,
  LoaderCircle,
  Lock,
  Mail,
  MapPin,
  Phone,
  PhoneCall,
  Play,
  Plus,
  RotateCcw,
  ShieldAlert,
  ShieldCheck,
  Smartphone,
  Trash2,
  Truck,
  UserCheck,
  UserPlus,
  Users,
  X,
  Zap,
} from 'lucide-react';
import type { EntraUser, OffboardRunMode } from './KeithOffboardModal';
import LiveSubmissionProgress, {
  useStagedSubmissionProgress,
  type ServerTimingsMs,
} from './LiveSubmissionProgress';
import {
  formatCellPhoneDot,
  generateKeithTempPassword,
  isValidKeithTempPassword,
  normalizeE164Phone,
  type OnboardOptionsResponse,
} from './KeithOnboardPanel';
import { createDefaultHrInput } from './HrNewHireWizard';
import {
  CERTIFICATION_ACRONYMS,
  EMPLOYMENT_TYPE_OPTIONS,
  MOBILE_DEVICE_TYPES,
  ONBOARD_DISTRIBUTION_LISTS,
  ONBOARD_M365_GROUPS,
  ORIENTATION_MODE_OPTIONS,
  PORTAL_DEPARTMENTS,
  PORTAL_LOCATIONS,
  PORTAL_REMOTE_LOCATIONS,
  type AliasCollisionResult,
  type CalendarAttendeeEntry,
  type CalendarAttendeesResponse,
  type CalendarInviteInput,
  type EmploymentType,
  type HrNewHireInput,
  type ItPart2Input,
  type MobileDeviceAsset,
  type MobileDeviceType,
  type OnboardLicenseTier,
  type OrientationMode,
  type PortalSubmissionRecord,
  type PortalUser,
  type ProvisioningJobState,
  type ProvisioningJobStatus,
  type ProvisioningJobStep,
} from '../types/portal';
import {
  DEFAULT_CALENDAR_OPTIONAL_LEADERS,
  DEFAULT_CALENDAR_REQUIRED_ATTENDEES,
  buildDefaultFirstDayNotes,
  buildDefaultFirstDaySubject,
  buildDisplayNameFromHr,
  buildDqOnboardingEmailHtml,
  filterNoMfaStagingUsers,
  formatCertificationLine,
  formatLicenseTierLabel,
  getRequestedMobileEquipment,
  isPersonalPhoneAppsRequested,
  isProtectedKeithOfficePhone,
  isStartingWithin48Hours,
  resolveAliasWithCollision,
  resolveEffectiveLocation,
  sanitizeMobileDevices,
  seedMobileDevicesFromHr,
} from '../utils/keithPortalBuilders';

/**
 * Compares YYYY-MM-DD against today's America/New_York (ET) calendar date using exact
 * integer UTC midnight day math — eliminates UTC off-by-one and DST fractional-day drift.
 */
function isStartingWithinDays(startDate: string | undefined, days: number): boolean {
  const raw = (startDate ?? '').trim();
  const match = /^(\d{4})-(\d{2})-(\d{2})/.exec(raw);
  if (!match) return false;
  const targetDayUtc = Date.UTC(Number(match[1]), Number(match[2]) - 1, Number(match[3]));
  if (Number.isNaN(targetDayUtc)) return false;

  let todayY: number;
  let todayM: number;
  let todayD: number;
  try {
    const etDateStr = new Intl.DateTimeFormat('en-CA', {
      timeZone: 'America/New_York',
      year: 'numeric',
      month: '2-digit',
      day: '2-digit',
    }).format(new Date());
    const tm = /^(\d{4})-(\d{2})-(\d{2})$/.exec(etDateStr);
    if (tm) {
      todayY = Number(tm[1]);
      todayM = Number(tm[2]) - 1;
      todayD = Number(tm[3]);
    } else {
      const now = new Date();
      todayY = now.getFullYear();
      todayM = now.getMonth();
      todayD = now.getDate();
    }
  } catch {
    const now = new Date();
    todayY = now.getFullYear();
    todayM = now.getMonth();
    todayD = now.getDate();
  }

  const todayUtc = Date.UTC(todayY, todayM, todayD);
  const diffDays = Math.round((targetDayUtc - todayUtc) / 86_400_000);
  return diffDays >= 0 && diffDays <= days;
}

function formatLastSyncedTime(iso?: string | null): { short: string; full: string } | null {
  if (!iso) return null;
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return null;
  const short = d.toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' });
  const full = d.toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' });
  return { short, full };
}

const DEFAULT_PROVISIONING_STEPS: ProvisioningJobStep[] = [
  { key: 'account', label: 'AD / Cloud Account', status: 'running', detail: 'Launching provisioning worker…' },
  { key: 'sync_nomfa', label: 'Entra Sync & No MFA', status: 'pending', detail: 'Queued' },
  { key: 'licenses', label: 'M365 Licenses', status: 'pending', detail: 'Queued' },
  { key: 'calendar', label: 'Calendar Reviewer', status: 'pending', detail: 'Queued' },
  { key: 'teams_phone', label: 'Teams Phone', status: 'pending', detail: 'Queued' },
  { key: 'groups', label: 'Groups, DLs & Shared Mailboxes', status: 'pending', detail: 'Queued' },
  { key: 'drive_access', label: 'Network Drive Access (AD GPO)', status: 'pending', detail: 'Queued' },
  { key: 'it_data_hub', label: 'IT Data Hub (Firebase) Sync & Verify', status: 'pending', detail: 'Queued' },
  { key: 'finalize', label: 'Audit, DQ Email & Cache Refresh', status: 'pending', detail: 'Queued' },
];

function isTerminalProvisioningState(state?: ProvisioningJobState | string | null): boolean {
  return (
    state === 'Completed' ||
    state === 'CompletedWithWarnings' ||
    state === 'WaitingForLicense' ||
    state === 'Failed'
  );
}

function LiveProvisioningStatusPanel({
  job,
  pollError,
  onClose,
  onRefreshNow,
  onBackToQueue,
  showBackToQueue,
}: {
  job: ProvisioningJobStatus;
  pollError: string | null;
  onClose?: () => void;
  onRefreshNow: () => void;
  onBackToQueue?: () => void;
  showBackToQueue?: boolean;
}) {
  const [showLogs, setShowLogs] = useState(job.state === 'Failed' || job.state === 'CompletedWithWarnings');
  const steps = Array.isArray(job.steps) && job.steps.length > 0 ? job.steps : DEFAULT_PROVISIONING_STEPS;
  const completedCount = steps.filter(
    (s) => s.status === 'completed' || s.status === 'skipped' || s.status === 'warning',
  ).length;
  const progressPct =
    job.state === 'Completed' || job.state === 'CompletedWithWarnings'
      ? 100
      : Math.max(8, Math.round((completedCount / steps.length) * 100));

  const stateMeta =
    job.state === 'Completed'
      ? {
          headerBg: 'bg-[#327864]',
          badgeBg: 'bg-white/20 text-white',
          label: 'Completed',
          barColor: 'bg-[#327864]',
        }
      : job.state === 'CompletedWithWarnings'
        ? {
            headerBg: 'bg-amber-600',
            badgeBg: 'bg-white/20 text-white',
            label: 'Completed with Warnings',
            barColor: 'bg-amber-500',
          }
        : job.state === 'WaitingForLicense'
          ? {
              headerBg: 'bg-amber-700',
              badgeBg: 'bg-white/20 text-white',
              label: 'Waiting for License (Auto-Watcher Active)',
              barColor: 'bg-amber-500',
            }
          : job.state === 'Failed'
            ? {
                headerBg: 'bg-red-700',
                badgeBg: 'bg-white/20 text-white',
                label: 'Provisioning Failed',
                barColor: 'bg-red-600',
              }
            : {
                headerBg: 'bg-[#4C4256]',
                badgeBg: 'bg-[#A0DDCF]/25 text-[#A0DDCF]',
                label: 'Running Live on KEITH-DC01',
                barColor: 'bg-[#327864]',
              };

  return (
    <section
      data-testid="live-provisioning-status-panel"
      className="overflow-hidden rounded-2xl border border-[#4C4256]/25 bg-white shadow-sm"
    >
      <div className={`flex flex-wrap items-center justify-between gap-3 px-5 py-3.5 text-white ${stateMeta.headerBg}`}>
        <div className="flex items-center gap-2.5">
          {job.state === 'Running' ? (
            <LoaderCircle className="h-5 w-5 shrink-0 animate-spin text-[#A0DDCF]" />
          ) : job.state === 'Completed' ? (
            <CircleCheck className="h-5 w-5 shrink-0 text-[#A0DDCF]" />
          ) : job.state === 'Failed' ? (
            <CircleX className="h-5 w-5 shrink-0 text-red-200" />
          ) : (
            <AlertTriangle className="h-5 w-5 shrink-0 text-amber-200" />
          )}
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="text-sm font-bold">
                Live Cloud Provisioning — {job.employeeName || job.handoffId}
              </h3>
              <span className={`rounded-full px-2.5 py-0.5 text-[10.5px] font-bold ${stateMeta.badgeBg}`}>
                {stateMeta.label}
              </span>
            </div>
            <p className="mt-0.5 text-[11px] text-white/85">
              {job.assignedEmail ? `${job.assignedEmail} · ` : ''}
              {job.currentStage || 'Executing provisioning steps'}
            </p>
          </div>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={onRefreshNow}
            className="inline-flex items-center gap-1 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-white/20"
          >
            <RotateCcw className="h-3 w-3" /> Check Now
          </button>
          {showBackToQueue && onBackToQueue && (
            <button
              type="button"
              onClick={onBackToQueue}
              className="inline-flex items-center gap-1 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-white/20"
            >
              <ArrowLeft className="h-3 w-3" /> Back to Queue
            </button>
          )}
          {onClose && isTerminalProvisioningState(job.state) && (
            <button
              type="button"
              onClick={onClose}
              aria-label="Dismiss provisioning status"
              className="inline-flex items-center gap-1 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-white/20"
            >
              <X className="h-3.5 w-3.5" /> Dismiss
            </button>
          )}
        </div>
      </div>

      <div className="space-y-3 p-5">
        {/* Progress bar */}
        <div>
          <div className="mb-1.5 flex items-center justify-between text-[11px] text-gray-500">
            <span>
              {completedCount} of {steps.length} provisioning stages finished
              {job.state === 'Running' ? ' · Auto-polling KEITH-DC01 every 5s' : ''}
            </span>
            <span className="font-mono font-bold text-[#4C4256]">{progressPct}%</span>
          </div>
          <div className="h-2 w-full overflow-hidden rounded-full bg-gray-100">
            <div
              className={`h-full rounded-full transition-all duration-500 ${stateMeta.barColor}`}
              style={{ width: `${progressPct}%` }}
            />
          </div>
        </div>

        {pollError && (
          <div className="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-medium text-amber-900">
            Status polling note: {pollError} (retrying automatically…)
          </div>
        )}

        {/* 7-Step Grid */}
        <ol className="grid grid-cols-1 gap-2 md:grid-cols-2">
          {steps.map((step, idx) => {
            const isDone = step.status === 'completed';
            const isRunning = step.status === 'running';
            const isWarn = step.status === 'warning';
            const isFail = step.status === 'failed';
            const isSkip = step.status === 'skipped';
            return (
              <li
                key={step.key}
                data-testid={`provisioning-step-${step.key}`}
                className={`flex items-start gap-2.5 rounded-xl border px-3 py-2.5 text-xs ${
                  isFail
                    ? 'border-red-300 bg-red-50/70'
                    : isWarn
                      ? 'border-amber-300 bg-amber-50/70'
                      : isRunning
                        ? 'border-[#327864]/45 bg-[#327864]/5 ring-1 ring-[#327864]/20'
                        : isDone
                          ? 'border-emerald-200 bg-emerald-50/40'
                          : 'border-gray-200 bg-[#F8FAFC]'
                }`}
              >
                <span className="mt-0.5 shrink-0">
                  {isDone ? (
                    <CircleCheck className="h-4 w-4 text-[#327864]" />
                  ) : isRunning ? (
                    <LoaderCircle className="h-4 w-4 animate-spin text-[#327864]" />
                  ) : isWarn ? (
                    <AlertTriangle className="h-4 w-4 text-amber-600" />
                  ) : isFail ? (
                    <CircleX className="h-4 w-4 text-red-600" />
                  ) : isSkip ? (
                    <span className="inline-flex h-4 w-4 items-center justify-center rounded-full bg-gray-200 text-[9px] font-bold text-gray-600">
                      —
                    </span>
                  ) : (
                    <span className="inline-flex h-4 w-4 items-center justify-center rounded-full border border-gray-300 bg-white text-[10px] font-bold text-gray-500">
                      {idx + 1}
                    </span>
                  )}
                </span>
                <div className="min-w-0 flex-1">
                  <div className="flex flex-wrap items-center justify-between gap-1">
                    <span className="font-bold text-[#4C4256]">{step.label}</span>
                    <span
                      className={`rounded-full px-1.5 py-0.5 text-[9.5px] font-bold uppercase ${
                        isDone
                          ? 'bg-[#327864]/15 text-[#327864]'
                          : isRunning
                            ? 'bg-[#536E83]/15 text-[#536E83]'
                            : isWarn
                              ? 'bg-amber-200 text-amber-900'
                              : isFail
                                ? 'bg-red-200 text-red-900'
                                : 'bg-gray-200 text-gray-600'
                      }`}
                    >
                      {step.status}
                    </span>
                  </div>
                  <p className="mt-0.5 break-words text-[11px] text-gray-600">{step.detail}</p>
                </div>
              </li>
            );
          })}
        </ol>

        {/* Expandable Live Execution Log & Failure Transcript */}
        <div className="border-t border-gray-100 pt-2">
          <button
            type="button"
            onClick={() => setShowLogs((v) => !v)}
            className="text-[11px] font-bold text-[#536E83] hover:underline"
          >
            {showLogs ? 'Hide' : 'Show'} Live KEITH-DC01 Execution Log ({job.log?.length ?? 0} lines)
          </button>
          {showLogs && (
            <div className="mt-2 space-y-2">
              <pre className="max-h-48 overflow-y-auto rounded-xl bg-[#1f1b24] p-3 font-mono text-[11px] leading-relaxed text-[#E5E7EB]">
                {job.log && job.log.length > 0 ? job.log.join('\n') : 'Waiting for first log entry…'}
              </pre>
              {job.transcriptTail && job.transcriptTail.length > 0 && (
                <div>
                  <p className="mb-1 text-[11px] font-bold text-red-700">
                    PowerShell Transcript Tail (Last {job.transcriptTail.length} Lines):
                  </p>
                  <pre className="max-h-44 overflow-y-auto rounded-xl border border-red-200 bg-red-950 p-3 font-mono text-[11px] leading-relaxed text-red-100">
                    {job.transcriptTail.join('\n')}
                  </pre>
                </div>
              )}
            </div>
          )}
        </div>
      </div>
    </section>
  );
}

export interface ItOnboardingWorkspaceProps {
  currentUser: PortalUser;
  directory: EntraUser[];
  options: OnboardOptionsResponse;
  optionsStatus?: 'loading' | 'live' | 'error';
  optionsSyncing?: boolean;
  optionsError?: string | null;
  onRefreshOptions?: (forceRefresh?: boolean) => void;
  pendingHandoffs: PortalSubmissionRecord[];
  allOnboardingSubmissions: PortalSubmissionRecord[];
  selectedHandoffId?: string | null;
  onSelectHandoffId: (handoffId: string | null) => void;
  runMode: OffboardRunMode;
  onCompleted: (record: PortalSubmissionRecord) => void;
  onDeleteDryRun?: (handoffId: string) => Promise<void>;
  onRescheduleStartDate?: (record: PortalSubmissionRecord) => void;
  onNavigateNewHire: () => void;
  onNavigateNoMfa: () => void;
}

export default function ItOnboardingWorkspace({
  currentUser,
  directory,
  options,
  optionsStatus = 'live',
  optionsSyncing = false,
  optionsError = null,
  onRefreshOptions,
  pendingHandoffs,
  allOnboardingSubmissions,
  selectedHandoffId,
  onSelectHandoffId,
  runMode,
  onCompleted,
  onDeleteDryRun,
  onRescheduleStartDate,
  onNavigateNewHire,
  onNavigateNoMfa,
}: ItOnboardingWorkspaceProps) {
  const uid = useId();

  const selectedHandoff = useMemo(
    () => pendingHandoffs.find((h) => h.handoffId === selectedHandoffId) ?? null,
    [pendingHandoffs, selectedHandoffId],
  );

  // Lock Part 2 strictly to Dry-Run Simulation when opening a Dry-Run HR handoff
  const isLockedDryRun = Boolean(selectedHandoff?.isDryRun);
  const effectiveRunMode: OffboardRunMode = isLockedDryRun ? 'DryRun' : runMode;

  // Editable Part 1 summary (populated from selected handoff)
  const [hr, setHr] = useState<HrNewHireInput>(() =>
    selectedHandoff?.hrData
      ? {
          ...createDefaultHrInput(),
          ...selectedHandoff.hrData,
          employmentType:
            selectedHandoff.employmentType || selectedHandoff.hrData.employmentType || 'Full-Time',
          orientationMode:
            selectedHandoff.orientationMode || selectedHandoff.hrData.orientationMode || 'In-Person',
          transitionNotes:
            selectedHandoff.transitionNotes ?? selectedHandoff.hrData.transitionNotes ?? '',
        }
      : createDefaultHrInput(),
  );
  const [includeAllSiteStaff, setIncludeAllSiteStaff] = useState(true);

  // IT Part 2 state
  const [tempPassword, setTempPassword] = useState(() => generateKeithTempPassword());
  const [copiedPwd, setCopiedPwd] = useState(false);
  const [licenseBundle, setLicenseBundle] = useState<OnboardLicenseTier>('StandardAndPhone');
  const [forceDqLicensePurchase, setForceDqLicensePurchase] = useState(false);
  const [teamsPhoneNumber, setTeamsPhoneNumber] = useState('');
  const [cellPhone, setCellPhone] = useState('');
  const [mobileDevices, setMobileDevices] = useState<MobileDeviceAsset[]>(() =>
    selectedHandoff?.mobileDevices?.length
      ? selectedHandoff.mobileDevices
      : seedMobileDevicesFromHr(selectedHandoff?.hrData),
  );
  const [executionMode, setExecutionMode] = useState<'Immediate' | 'Scheduled'>('Immediate');
  const [scheduledTime, setScheduledTime] = useState('');

  // Alias & collision state
  const [aliasChecking, setAliasChecking] = useState(false);
  const [aliasResult, setAliasResult] = useState<AliasCollisionResult | null>(null);

  // 1st Day Calendar Invite (IT@keithteam.com) state — all hooks declared above conditional returns
  const [calRosterLoading, setCalRosterLoading] = useState(false);
  const [calAdSynced, setCalAdSynced] = useState(false);
  const [graphCalendarPermissionReady, setGraphCalendarPermissionReady] = useState<boolean | null>(null);
  const [calDefaultRequired, setCalDefaultRequired] = useState<CalendarAttendeeEntry[]>(
    DEFAULT_CALENDAR_REQUIRED_ATTENDEES,
  );
  const [calDynamicOptional, setCalDynamicOptional] = useState<CalendarAttendeeEntry[]>(
    DEFAULT_CALENDAR_OPTIONAL_LEADERS,
  );
  const [calEnabled, setCalEnabled] = useState(true);
  const [calSubject, setCalSubject] = useState('');
  const [calSubjectTouched, setCalSubjectTouched] = useState(false);
  const [calDate, setCalDate] = useState('');
  const [calStartTime, setCalStartTime] = useState('08:00');
  const [calEndTime, setCalEndTime] = useState('08:30');
  const [calLocation, setCalLocation] = useState('');
  const [calLocationTouched, setCalLocationTouched] = useState(false);
  const [calNotes, setCalNotes] = useState('');
  const [calNotesTouched, setCalNotesTouched] = useState(false);
  const [calRequired, setCalRequired] = useState<string[]>(() =>
    DEFAULT_CALENDAR_REQUIRED_ATTENDEES.map((a) => a.email),
  );
  const [calOptional, setCalOptional] = useState<string[]>(() =>
    DEFAULT_CALENDAR_OPTIONAL_LEADERS.map((a) => a.email),
  );
  const [calNewReqInput, setCalNewReqInput] = useState('');
  const [calNewOptInput, setCalNewOptInput] = useState('');
  const [calDryRunSendToSelf, setCalDryRunSendToSelf] = useState(false);
  const [calAttendeesInitializedFor, setCalAttendeesInitializedFor] = useState<string | null>(null);

  // Execution & Delete state
  const [submitting, setSubmitting] = useState(false);
  const [deletingId, setDeletingId] = useState<string | null>(null);
  const [banner, setBanner] = useState<{ tone: 'success' | 'error' | 'info'; text: string } | null>(null);
  const [activeJobId, setActiveJobId] = useState<string | null>(null);
  const [activeJobRecord, setActiveJobRecord] = useState<PortalSubmissionRecord | null>(null);
  const [liveJob, setLiveJob] = useState<ProvisioningJobStatus | null>(null);
  const [liveJobPollError, setLiveJobPollError] = useState<string | null>(null);
  const notifiedTerminalJobRef = useRef<string | null>(null);
  const part2Stages = useMemo(
    () => [
      'Validating provisioning & mobile asset inputs',
      effectiveRunMode === 'DryRun'
        ? 'Simulating AD / M365 steps (Dry-Run)'
        : 'Dispatching KEITH-DC01 provisioning engine',
      'Preparing 1st Day calendar invite & job payload',
      'Recording audit trail',
    ],
    [effectiveRunMode],
  );
  const part2Progress = useStagedSubmissionProgress(part2Stages.length);

  // Active / In-Flight Provisioning & License Watcher records from live submissions ledger
  const inFlightProvisioningRecords = useMemo(() => {
    const pendingSet = new Set(pendingHandoffs.map((h) => h.handoffId));
    return allOnboardingSubmissions.filter((s) => {
      if (s.isDryRun) return false;
      if (pendingSet.has(s.handoffId)) return false;
      const st = String(s.status ?? '');
      const ps = String(s.provisioningStatus ?? '');
      return (
        st === 'In Progress' ||
        st === 'WaitingForLicense' ||
        ps === 'Running' ||
        ps === 'WaitingForLicense'
      );
    });
  }, [allOnboardingSubmissions, pendingHandoffs]);

  const fetchProvisioningJobStatus = async (handoffId: string): Promise<ProvisioningJobStatus | null> => {
    try {
      const res = await fetch(`/api/onboard/job-status?handoffId=${encodeURIComponent(handoffId)}`, {
        method: 'GET',
        headers: {
          Accept: 'application/json',
          'x-keith-user-email': currentUser.email,
          'x-keith-user-role': currentUser.role,
        },
        cache: 'no-store',
        signal: AbortSignal.timeout(15_000),
      });
      const text = await res.text();
      if (!res.ok) {
        let errMsg = `HTTP ${res.status}`;
        try {
          const errJson = JSON.parse(text) as { error?: string };
          if (errJson.error) errMsg = errJson.error;
        } catch {
          /* raw text */
        }
        setLiveJobPollError(errMsg);
        return null;
      }
      const parsed = JSON.parse(text) as { ok?: boolean; job?: ProvisioningJobStatus; error?: string };
      if (!parsed.ok || !parsed.job) {
        setLiveJobPollError(parsed.error || 'Invalid job status payload.');
        return null;
      }
      setLiveJobPollError(null);
      setLiveJob(parsed.job);
      return parsed.job;
    } catch (err) {
      setLiveJobPollError(err instanceof Error ? err.message : 'Unable to reach /api/onboard/job-status');
      return null;
    }
  };

  // Poll GET /api/onboard/job-status?handoffId=... every 5 seconds until terminal state
  useEffect(() => {
    if (!activeJobId) return;
    let cancelled = false;
    let timerId: ReturnType<typeof setInterval> | null = null;

    const handleJobSnapshot = (job: ProvisioningJobStatus | null) => {
      if (cancelled || !job) return;
      if (isTerminalProvisioningState(job.state)) {
        if (timerId) {
          clearInterval(timerId);
          timerId = null;
        }
        const termKey = `${job.handoffId}:${job.state}:${job.completedAt ?? job.updatedAt ?? ''}`;
        if (notifiedTerminalJobRef.current !== termKey) {
          notifiedTerminalJobRef.current = termKey;
          const baseRec =
            activeJobRecord ??
            allOnboardingSubmissions.find((s) => s.handoffId === job.handoffId) ??
            null;
          if (baseRec) {
            const nextStatus: PortalSubmissionRecord['status'] =
              job.state === 'Completed'
                ? 'Completed'
                : job.state === 'CompletedWithWarnings'
                  ? 'CompletedWithWarnings'
                  : job.state === 'WaitingForLicense'
                    ? 'WaitingForLicense'
                    : 'Failed';
            onCompleted({
              ...baseRec,
              status: nextStatus,
              provisioningStatus: job.state,
              updatedAt: job.updatedAt || new Date().toISOString(),
              completedAt: job.completedAt || baseRec.completedAt,
              executionLog: Array.isArray(job.log) ? job.log : baseRec.executionLog,
            });
          } else {
            onRefreshOptions?.(false);
          }
        }
      }
    };

    void fetchProvisioningJobStatus(activeJobId).then(handleJobSnapshot);

    timerId = setInterval(() => {
      void fetchProvisioningJobStatus(activeJobId).then(handleJobSnapshot);
    }, 5_000);

    return () => {
      cancelled = true;
      if (timerId) clearInterval(timerId);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeJobId, currentUser.email, currentUser.role]);

  // Reload editable HR summary & pre-populate reserved email whenever selectedHandoff changes
  useEffect(() => {
    if (selectedHandoff?.hrData) {
      setHr({
        ...createDefaultHrInput(),
        ...selectedHandoff.hrData,
        employmentType:
          selectedHandoff.employmentType || selectedHandoff.hrData.employmentType || 'Full-Time',
        orientationMode:
          selectedHandoff.orientationMode || selectedHandoff.hrData.orientationMode || 'In-Person',
        transitionNotes:
          selectedHandoff.transitionNotes ?? selectedHandoff.hrData.transitionNotes ?? '',
      });
      const preEmail = (selectedHandoff.assignedEmail || selectedHandoff.proposedEmail || '').trim();
      if (preEmail && preEmail.includes('@')) {
        const preAlias = preEmail.split('@')[0];
        const isPrimaryAvail = selectedHandoff.isPrimaryEmailAvailable !== false;
        setAliasResult({
          primaryAlias: preAlias,
          primaryEmail: preEmail,
          isPrimaryAvailable: isPrimaryAvail,
          fallbackAlias: preAlias,
          fallbackEmail: preEmail,
          effectiveAlias: preAlias,
          effectiveEmail: preEmail,
          explanation: selectedHandoff.emailCollisionNote || undefined,
          collisionDetected: !isPrimaryAvail,
          collisionReason: !isPrimaryAvail ? selectedHandoff.emailCollisionNote : undefined,
          available: true,
          source: 'live',
        });
      }
      setIncludeAllSiteStaff(true);
      setTempPassword(generateKeithTempPassword());
      setTeamsPhoneNumber('');
      setCellPhone('');
      setMobileDevices(
        selectedHandoff.mobileDevices?.length
          ? selectedHandoff.mobileDevices.map((d, idx) => ({ ...d, id: d.id || `loaded-${idx}` }))
          : seedMobileDevicesFromHr(selectedHandoff.hrData),
      );
      setForceDqLicensePurchase(false);
      setExecutionMode('Immediate');
      setScheduledTime('');
      setCalEnabled(true);
      setCalSubjectTouched(false);
      setCalLocationTouched(false);
      setCalNotesTouched(false);
      setCalDate(selectedHandoff.startDate || selectedHandoff.hrData.startDate || '');
      setCalStartTime('08:00');
      setCalEndTime('08:30');
      setCalDryRunSendToSelf(false);
      setCalNewReqInput('');
      setCalNewOptInput('');
      setCalAttendeesInitializedFor(null);
      setBanner(null);
      part2Progress.reset();
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedHandoff]);

  // Load dynamic AD VP/EVP calendar roster & Graph Calendars.ReadWrite status when opening a handoff
  useEffect(() => {
    if (!selectedHandoff) return;
    let cancelled = false;
    setCalRosterLoading(true);
    fetch('/api/calendar-attendees', {
      method: 'GET',
      headers: {
        Accept: 'application/json',
        'x-keith-user-email': currentUser.email,
        'x-keith-user-role': currentUser.role,
      },
      cache: 'no-store',
    })
      .then(async (res) => {
        if (!res.ok) throw new Error(`HTTP ${res.status}`);
        const ct = res.headers.get('content-type') ?? '';
        const text = await res.text();
        if (/text\/html/i.test(ct) || /^\s*<!doctype html/i.test(text)) {
          throw new Error('Non-JSON response');
        }
        return JSON.parse(text) as CalendarAttendeesResponse;
      })
      .then((data) => {
        if (cancelled) return;
        const reqEntries =
          Array.isArray(data.defaultRequired) && data.defaultRequired.length > 0
            ? data.defaultRequired
            : DEFAULT_CALENDAR_REQUIRED_ATTENDEES;
        const optEntries =
          Array.isArray(data.dynamicOptional) && data.dynamicOptional.length > 0
            ? data.dynamicOptional
            : DEFAULT_CALENDAR_OPTIONAL_LEADERS;
        setCalDefaultRequired(reqEntries);
        setCalDynamicOptional(optEntries);
        setGraphCalendarPermissionReady(Boolean(data.graphCalendarPermissionReady));
        setCalAdSynced(Boolean(data.adSynced));
      })
      .catch(() => {
        if (cancelled) return;
        setCalDefaultRequired(DEFAULT_CALENDAR_REQUIRED_ATTENDEES);
        setCalDynamicOptional(DEFAULT_CALENDAR_OPTIONAL_LEADERS);
        setGraphCalendarPermissionReady(null);
        setCalAdSynced(false);
      })
      .finally(() => {
        if (!cancelled) setCalRosterLoading(false);
      });
    return () => {
      cancelled = true;
    };
  }, [selectedHandoff, currentUser.email, currentUser.role]);

  // Resolve Supervisor/Manager email (directly from HR or matched in directory)
  const resolvedSupervisorEmail = useMemo(() => {
    const direct = (hr.supervisorEmail || '').trim();
    if (direct && direct.includes('@')) return direct;
    const alias = (hr.supervisorAlias || '').trim().toLowerCase();
    const name = (hr.supervisorName || '').trim().toLowerCase();
    if (!alias && !name) return '';
    const match = directory.find((u) => {
      const uAlias = (u.alias || '').trim().toLowerCase();
      const uName = (u.displayName || '').trim().toLowerCase();
      return (alias && uAlias === alias) || (name && uName === name);
    });
    return match?.mail?.trim() || '';
  }, [hr.supervisorEmail, hr.supervisorAlias, hr.supervisorName, directory]);

  // Seed deduplicated Required (+ Supervisor) and Optional (minus Required) once per handoff/roster load
  useEffect(() => {
    if (!selectedHandoff || calRosterLoading) return;
    const initKey = `${selectedHandoff.handoffId}|${calDefaultRequired.length}|${calDynamicOptional.length}|${resolvedSupervisorEmail.toLowerCase()}`;
    if (calAttendeesInitializedFor === initKey) return;

    const reqSet = new Set<string>();
    const reqEmails: string[] = [];
    const pushReq = (em: string) => {
      const clean = em.trim();
      const low = clean.toLowerCase();
      if (clean && clean.includes('@') && !reqSet.has(low)) {
        reqSet.add(low);
        reqEmails.push(clean);
      }
    };
    for (const a of calDefaultRequired) pushReq(a.email);
    if (resolvedSupervisorEmail) pushReq(resolvedSupervisorEmail);

    const optSet = new Set<string>();
    const optEmails: string[] = [];
    for (const a of calDynamicOptional) {
      const clean = (a.email || '').trim();
      const low = clean.toLowerCase();
      if (clean && clean.includes('@') && !reqSet.has(low) && !optSet.has(low)) {
        optSet.add(low);
        optEmails.push(clean);
      }
    }

    setCalRequired(reqEmails);
    setCalOptional(optEmails);
    setCalAttendeesInitializedFor(initKey);
  }, [
    selectedHandoff,
    calRosterLoading,
    calDefaultRequired,
    calDynamicOptional,
    resolvedSupervisorEmail,
    calAttendeesInitializedFor,
  ]);

  // Keep default Subject, Location, and Notes in sync with HR details until IT manually overrides them
  const computedCalLocation = useMemo(() => resolveEffectiveLocation(hr), [hr]);
  const computedCalSubject = useMemo(
    () =>
      buildDefaultFirstDaySubject(
        buildDisplayNameFromHr(hr) || selectedHandoff?.employeeName || 'New Hire',
        hr.employmentType || selectedHandoff?.employmentType || 'Full-Time',
        hr.professionalTitle || selectedHandoff?.title || '',
      ),
    [hr, selectedHandoff],
  );
  const computedCalNotes = useMemo(
    () =>
      buildDefaultFirstDayNotes(
        hr.orientationMode || selectedHandoff?.orientationMode || 'In-Person',
        hr.transitionNotes ?? selectedHandoff?.transitionNotes ?? '',
      ),
    [hr.orientationMode, hr.transitionNotes, selectedHandoff],
  );

  useEffect(() => {
    if (!selectedHandoff || calSubjectTouched) return;
    setCalSubject(computedCalSubject);
  }, [selectedHandoff, calSubjectTouched, computedCalSubject]);

  useEffect(() => {
    if (!selectedHandoff || calLocationTouched) return;
    setCalLocation(computedCalLocation);
  }, [selectedHandoff, calLocationTouched, computedCalLocation]);

  useEffect(() => {
    if (!selectedHandoff || calNotesTouched) return;
    setCalNotes(computedCalNotes);
  }, [selectedHandoff, calNotesTouched, computedCalNotes]);

  const attendeeLabelMap = useMemo(() => {
    const map = new Map<string, string>();
    for (const a of [...calDefaultRequired, ...calDynamicOptional]) {
      if (a.email && a.name) map.set(a.email.toLowerCase(), a.name);
    }
    for (const u of directory) {
      if (u.mail && u.displayName && !map.has(u.mail.toLowerCase())) {
        map.set(u.mail.toLowerCase(), u.displayName);
      }
    }
    return map;
  }, [calDefaultRequired, calDynamicOptional, directory]);

  const addRequiredAttendee = () => {
    const email = calNewReqInput.trim();
    if (!email || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return;
    const low = email.toLowerCase();
    setCalRequired((prev) => (prev.some((e) => e.toLowerCase() === low) ? prev : [...prev, email]));
    // Auto-promote out of Optional if present
    setCalOptional((prev) => prev.filter((e) => e.toLowerCase() !== low));
    setCalNewReqInput('');
  };

  const removeRequiredAttendee = (email: string) => {
    const low = email.toLowerCase();
    setCalRequired((prev) => prev.filter((e) => e.toLowerCase() !== low));
  };

  const addOptionalAttendee = () => {
    const email = calNewOptInput.trim();
    if (!email || !/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) return;
    const low = email.toLowerCase();
    if (calRequired.some((e) => e.toLowerCase() === low)) {
      setCalNewOptInput('');
      return;
    }
    setCalOptional((prev) => (prev.some((e) => e.toLowerCase() === low) ? prev : [...prev, email]));
    setCalNewOptInput('');
  };

  const removeOptionalAttendee = (email: string) => {
    const low = email.toLowerCase();
    setCalOptional((prev) => prev.filter((e) => e.toLowerCase() !== low));
  };

  // Auto-resolve enforced Rule 1 -> Rule 2 KEITH alias with AD/M365 collision detection
  const runAliasCheck = async (first = hr.firstName, last = hr.lastName) => {
    if (!first.trim() || !last.trim()) {
      setAliasResult(null);
      return;
    }
    setAliasChecking(true);
    try {
      const result = await resolveAliasWithCollision(first, last, directory, {
        middleName: hr.middleName,
        excludeHandoffId: selectedHandoff?.handoffId,
      });
      setAliasResult(result);
    } finally {
      setAliasChecking(false);
    }
  };

  useEffect(() => {
    if (!selectedHandoff) return;
    const t = setTimeout(() => {
      void runAliasCheck(hr.firstName, hr.lastName);
    }, 280);
    return () => clearTimeout(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [selectedHandoff, hr.firstName, hr.middleName, hr.lastName, directory]);

  // Filtered No-MFA staging count (permanently excludes KB4Admin + Crew/Rooms/Service accounts)
  const filteredStagingUsers = useMemo(
    () => filterNoMfaStagingUsers(options.noMfaStagingUsers),
    [options.noMfaStagingUsers],
  );

  // Upcoming 1st Days within next 14 days (strictly excludes isDryRun & Cancelled/Deleted; includes Pending IT / In Progress / Scheduled / Completed)
  const upcomingHires = useMemo(
    () =>
      allOnboardingSubmissions.filter((s) => {
        if (s.isDryRun) return false;
        const st = String(s.status ?? '').trim().toLowerCase();
        if (st === 'cancelled' || st === 'canceled' || st === 'deleted') return false;
        const effectiveStartDate = s.startDate || s.hrData?.startDate;
        return isStartingWithinDays(effectiveStartDate, 14);
      }),
    [allOnboardingSubmissions],
  );
  const urgentPendingCount = useMemo(
    () => pendingHandoffs.filter((h) => !h.isDryRun && isStartingWithin48Hours(h.startDate || '')).length,
    [pendingHandoffs],
  );
  const dryRunPendingCount = useMemo(
    () => pendingHandoffs.filter((h) => Boolean(h.isDryRun)).length,
    [pendingHandoffs],
  );

  // Phone collision & protected office line check
  const normalizedPhone = useMemo(() => normalizeE164Phone(teamsPhoneNumber), [teamsPhoneNumber]);
  const isProtectedOfficePhoneSelected = useMemo(
    () => isProtectedKeithOfficePhone(teamsPhoneNumber),
    [teamsPhoneNumber],
  );
  const assignedPhoneCollision = useMemo(
    () =>
      normalizedPhone
        ? options.phones.assigned.find((p) => normalizeE164Phone(p.telephoneNumber) === normalizedPhone)
        : undefined,
    [options.phones.assigned, normalizedPhone],
  );

  // License stock (only treat as out-of-stock when live M365 data has loaded)
  const isOptionsLive = Boolean(options.isLive);
  const lastSyncedInfo = useMemo(() => formatLastSyncedTime(options.refreshedAt), [options.refreshedAt]);
  const bundleAvailable = options.licenses.bundles[licenseBundle]?.available ?? 0;
  const licenseOutOfStock = isOptionsLive && bundleAvailable <= 0;
  const needsDqLicensePurchase = licenseOutOfStock || forceDqLicensePurchase;

  const isNoComputer = hr.provideComputer === 'No';
  const isCloudOnlyUser = isNoComputer || licenseBundle === 'BusinessBasic';

  useEffect(() => {
    if (hr.provideComputer === 'No' && (!hr.excludeFromKnowBe4 || hr.provideRemoteWorkstation !== 'No')) {
      setHr((p) => ({
        ...p,
        provideRemoteWorkstation: 'No',
        provideRemoteWorkstationOtherText: '',
        excludeFromKnowBe4: true,
      }));
    }
  }, [hr.provideComputer, hr.excludeFromKnowBe4, hr.provideRemoteWorkstation]);

  const targetOu = isCloudOnlyUser
    ? 'Entra ID Cloud-Only Account (No Windows AD)'
    : hr.excludeFromKnowBe4
      ? 'OU=KB4 Exclusions,DC=kaai,DC=local'
      : 'OU=Users (Sync),DC=kaai,DC=local';

  const effectiveAlias = aliasResult?.effectiveAlias ?? '';
  const effectiveEmail = aliasResult?.effectiveEmail ?? '';
  const passwordValid = isValidKeithTempPassword(tempPassword);

  const sanitizedMobileDevices = useMemo(() => sanitizeMobileDevices(mobileDevices), [mobileDevices]);
  const requestedMobileItems = useMemo(() => getRequestedMobileEquipment(hr), [hr]);
  const personalAppsRequested = isPersonalPhoneAppsRequested(hr, selectedHandoff?.installMobileApps);

  const addMobileDeviceRow = (defaultType: MobileDeviceType = 'Phone') => {
    setMobileDevices((prev) => [
      ...prev,
      {
        id: `dev-${Date.now()}-${prev.length}`,
        deviceType: defaultType,
        phoneNumber: '',
        simNumber: '',
        imei: '',
        manufacturer: '',
        model: '',
      },
    ]);
  };

  const updateMobileDeviceRow = (index: number, patch: Partial<MobileDeviceAsset>) => {
    setMobileDevices((prev) => prev.map((row, i) => (i === index ? { ...row, ...patch } : row)));
  };

  const removeMobileDeviceRow = (index: number) => {
    setMobileDevices((prev) => prev.filter((_, i) => i !== index));
  };

  const itPart2: ItPart2Input = useMemo(
    () => ({
      alias: effectiveAlias,
      email: effectiveEmail,
      aliasFallbackUsed: Boolean(aliasResult?.collisionDetected),
      aliasCollisionReason: aliasResult?.collisionReason,
      tempPassword,
      licenseBundle,
      licenseOutOfStock,
      forceDqLicensePurchase,
      teamsPhoneNumber: licenseBundle === 'StandardAndPhone' ? normalizedPhone : '',
      cellPhone: cellPhone.trim(),
      targetOu,
      addToNoMfaGroup: !isCloudOnlyUser,
      executionMode,
      scheduledTime: executionMode === 'Scheduled' ? scheduledTime : '',
      includeAllSiteStaff,
      mobileDevices: sanitizedMobileDevices,
    }),
    [
      effectiveAlias,
      effectiveEmail,
      aliasResult,
      tempPassword,
      licenseBundle,
      licenseOutOfStock,
      forceDqLicensePurchase,
      normalizedPhone,
      cellPhone,
      targetOu,
      isCloudOnlyUser,
      executionMode,
      scheduledTime,
      includeAllSiteStaff,
      sanitizedMobileDevices,
    ],
  );

  const dqEmailHtml = useMemo(
    () =>
      buildDqOnboardingEmailHtml(
        hr,
        itPart2,
        selectedHandoff?.submittedByName || currentUser.displayName,
        currentUser.displayName,
      ),
    [hr, itPart2, selectedHandoff, currentUser.displayName],
  );

  const blockers = useMemo(() => {
    const b: string[] = [];
    if (!hr.firstName.trim() || !hr.lastName.trim()) b.push('Enter employee First and Last Name.');
    if (!effectiveAlias) b.push('Email alias could not be generated.');
    if (aliasResult && !aliasResult.available) b.push(`Both Rule 1 and Rule 2 aliases collided for ${effectiveEmail}.`);
    if (!passwordValid) b.push('Temporary password must be 8–16 characters.');
    if (licenseBundle === 'StandardAndPhone' && isProtectedOfficePhoneSelected) {
      b.push(`Blocked: ${teamsPhoneNumber.trim()} is a protected KEITH main office line and cannot be assigned.`);
    }
    if (licenseBundle === 'StandardAndPhone' && assignedPhoneCollision) {
      b.push(`Selected Teams phone ${normalizedPhone} is already assigned.`);
    }
    const itRestrictedDrives =
      !isCloudOnlyUser && !hr.noAdditionalDriveAccess
        ? ONBOARD_DRIVE_ACCESS_OPTIONS.filter((d) => d.approvalRequired && (hr.requestedDrives ?? []).includes(d.adGroup))
        : [];
    if (itRestrictedDrives.length > 0 && !hr.itDriveApprovalConfirmed) {
      b.push('Confirm IT approval sign-off for restricted network drive(s): ' + itRestrictedDrives.map((d) => d.letter + ' ' + d.label).join(', ') + '.');
    }
    if (executionMode === 'Scheduled') {
      if (!scheduledTime) b.push('Choose a scheduled execution time.');
      else if (new Date(scheduledTime).getTime() <= Date.now()) b.push('Scheduled time must be in the future.');
    }
    return b;
  }, [hr, isCloudOnlyUser, effectiveAlias, aliasResult, effectiveEmail, passwordValid, licenseBundle, isProtectedOfficePhoneSelected, teamsPhoneNumber, assignedPhoneCollision, normalizedPhone, executionMode, scheduledTime]);

  const copyPassword = async () => {
    try {
      await navigator.clipboard.writeText(tempPassword);
      setCopiedPwd(true);
      setTimeout(() => setCopiedPwd(false), 1800);
    } catch {
      /* ignore */
    }
  };

  const handleExecutePart2 = async () => {
    if (!selectedHandoff || blockers.length > 0 || submitting) return;
    setSubmitting(true);
    setBanner(null);

    const isDryRun = effectiveRunMode === 'DryRun';
    part2Progress.start(isDryRun ? [220, 650, 1200] : [350, 1600, 3400]);
    const fullName = buildDisplayNameFromHr(hr);
    const m365Final = [
      ...(includeAllSiteStaff ? ['All Site Staff'] : []),
      ...hr.m365Groups,
      ...(hr.m365GroupOtherText.trim() ? [hr.m365GroupOtherText.trim()] : []),
    ].filter((v, i, a) => v && a.indexOf(v) === i);

    const calendarInvitePayload: CalendarInviteInput = {
      enabled: calEnabled,
      subject: calSubject.trim() || computedCalSubject,
      date: calDate || hr.startDate || selectedHandoff.startDate || '',
      startTime: calStartTime || '08:00',
      endTime: calEndTime || '08:30',
      location: calLocation.trim() || computedCalLocation,
      notes: calNotes.trim() || computedCalNotes,
      requiredAttendees: calRequired,
      optionalAttendees: calOptional.filter(
        (opt) => !calRequired.some((req) => req.toLowerCase() === opt.toLowerCase()),
      ),
      dryRunSendToSelf: isDryRun ? calDryRunSendToSelf : false,
    };

    try {
      part2Progress.setStage(1);
      const res = await fetch('/api/onboard/it-complete', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'x-keith-user-email': currentUser.email,
          'x-keith-user-role': currentUser.role,
        },
        body: JSON.stringify({
          handoffId: selectedHandoff.handoffId,
          isDryRun,
          hrData: hr,
          itData: itPart2,
          calendarInvite: calendarInvitePayload,
          m365GroupsFinal: m365Final,
          distributionListsFinal: hr.distributionLists,
          driveAccessGroupsFinal: isCloudOnlyUser || hr.noAdditionalDriveAccess ? [] : (hr.requestedDrives ?? []),
          noAdditionalDriveAccess: Boolean(hr.noAdditionalDriveAccess),
          driveAccessApprovalNote: (hr.driveAccessApprovalNote ?? '').trim(),
          certificationsLine: formatCertificationLine(hr),
          dqEmailHtml,
          employeeName: fullName,
          proposedEmail: effectiveEmail,
          assignedEmail: effectiveEmail,
          emailCollisionNote: aliasResult?.explanation || selectedHandoff.emailCollisionNote || '',
          isPrimaryEmailAvailable: aliasResult ? aliasResult.isPrimaryAvailable !== false && !aliasResult.collisionDetected : true,
          employmentType: hr.employmentType || selectedHandoff.employmentType || 'Full-Time',
          orientationMode: hr.orientationMode || selectedHandoff.orientationMode || 'In-Person',
          transitionNotes: hr.transitionNotes ?? selectedHandoff.transitionNotes ?? '',
          installMobileApps: hr.installMobileApps,
          mobileDevices: sanitizedMobileDevices,
          title: hr.professionalTitle.trim(),
          department: hr.department,
          location: resolveEffectiveLocation(hr),
          startDate: hr.startDate,
          submittedByName: selectedHandoff.submittedByName || currentUser.displayName,
          submittedByEmail: selectedHandoff.submittedByEmail || currentUser.email,
          executedByName: currentUser.displayName,
          executedByEmail: currentUser.email,
          portalOrigin: 'https://keith-dc01:8765',
        }),
      });
      part2Progress.setStage(2);
      const text = await res.text();
      if (!res.ok) throw new Error(text || `HTTP ${res.status}`);
      part2Progress.setStage(3);
      const parsed = JSON.parse(text) as {
        record?: PortalSubmissionRecord;
        timingsMs?: ServerTimingsMs;
        provisioningStatus?: ProvisioningJobState;
        jobId?: string;
      };
      if (!parsed.record) throw new Error('Invalid completion response from server.');

      part2Progress.complete(parsed.timingsMs ?? null);
      const calStat = parsed.record.calendarStatus;
      const calSuffix =
        calStat === 'Created'
          ? ' 1st Day calendar invite posted on IT@keithteam.com.'
          : calStat === 'DryRunCreated'
            ? ` [DRY-RUN] test calendar invite posted ONLY to ${currentUser.email}.`
            : calStat === 'PermissionRequired'
              ? ' Note: Graph Calendars.ReadWrite consent is required to post the 1st Day calendar invite.'
              : '';

      const provStatus = parsed.provisioningStatus ?? parsed.record.provisioningStatus;
      if (!isDryRun && provStatus === 'Running') {
        const jobId = parsed.jobId || parsed.record.handoffId;
        notifiedTerminalJobRef.current = null;
        setActiveJobRecord(parsed.record);
        setLiveJobPollError(null);
        setLiveJob({
          handoffId: jobId,
          employeeName: fullName,
          assignedEmail: effectiveEmail,
          licenseBundle,
          state: 'Running',
          currentStage: 'Launching KEITH-DC01 Provisioning Engine…',
          startedAt: new Date().toISOString(),
          updatedAt: new Date().toISOString(),
          completedAt: null,
          steps: DEFAULT_PROVISIONING_STEPS,
          log: parsed.record.executionLog ?? [],
        });
        setActiveJobId(jobId);
        setBanner({
          tone: 'info',
          text: `Live provisioning started on KEITH-DC01 for ${fullName} (${effectiveEmail}). Tracking AD, Entra Sync, Licenses, Calendar, Teams Phone, Groups & DQ Email below.${calSuffix}`,
        });
        return;
      }

      setBanner({
        tone: 'success',
        text: isDryRun
          ? selectedHandoff.isDryRun
            ? `End-to-End Dry-Run completed for ${fullName} (${effectiveEmail}). Zero AD/M365 changes made.${calSuffix}`
            : `Dry-Run completed for ${fullName} (${effectiveEmail}). HR queue & status remain untouched.${calSuffix}`
          : `Provisioned ${fullName} (${effectiveEmail}) and sent Dynamic Quest checklist (internal IT CC only).${calSuffix}`,
      });
      onCompleted(parsed.record);
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Provisioning failed.';
      setBanner({ tone: 'error', text: msg });
      part2Progress.fail(msg);
    } finally {
      setSubmitting(false);
    }
  };

  const handleQueueDeleteDryRun = async (handoffId: string) => {
    if (!onDeleteDryRun || deletingId) return;
    setDeletingId(handoffId);
    try {
      await onDeleteDryRun(handoffId);
    } finally {
      setDeletingId(null);
    }
  };

  const fullName = buildDisplayNameFromHr(hr) || selectedHandoff?.employeeName || 'New Hire';
  const showShippingBox = (hr.provideComputer !== 'No' || hr.provideRemoteWorkstation !== 'No') && hr.shippingAddress.trim();

  /* ==================== PART 2 ACTIVE HANDOFF VIEW ==================== */
  if (selectedHandoff) {
    return (
      <div className="min-h-full bg-[#F8FAFC] px-6 py-5" data-testid="it-onboarding-workspace">
        <div className="mx-auto max-w-[1440px] space-y-4">
          {isLockedDryRun ? (
            <div
              data-testid="it-part2-dryrun-locked-banner"
              className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-amber-300 bg-amber-50 px-4 py-2.5 text-xs font-medium text-amber-950"
            >
              <div className="flex items-center gap-2">
                <Lock className="h-4 w-4 shrink-0 text-amber-600" />
                <span>
                  <strong className="uppercase tracking-wide text-amber-800">Dry-Run Simulation Locked:</strong> This handoff was submitted as a Part 1 Dry-Run test. Live AD/M365 provisioning is disabled to prevent accidental production changes.
                </span>
              </div>
              {onDeleteDryRun && (
                <button
                  type="button"
                  disabled={deletingId === selectedHandoff.handoffId}
                  onClick={() => void handleQueueDeleteDryRun(selectedHandoff.handoffId)}
                  className="inline-flex items-center gap-1 rounded-lg border border-amber-400 bg-white px-2.5 py-1 text-[11px] font-bold text-amber-900 hover:bg-amber-100 disabled:opacity-60"
                >
                  {deletingId === selectedHandoff.handoffId ? (
                    <LoaderCircle className="h-3 w-3 animate-spin" />
                  ) : (
                    <Trash2 className="h-3 w-3 text-red-600" />
                  )}
                  Delete Dry-Run
                </button>
              )}
            </div>
          ) : effectiveRunMode === 'DryRun' ? (
            <div className="flex items-center gap-2 rounded-xl border border-[#536E83]/25 bg-[#536E83]/8 px-4 py-2 text-xs font-medium text-[#536E83]">
              <FlaskConical className="h-4 w-4 shrink-0" />
              <span>
                <strong>Dry-Run Simulation Active:</strong> Tests email formatting and ledger recording without making AD/M365 changes, sending external emails, or flipping HR&apos;s queue status.
              </span>
            </div>
          ) : null}

          {/* Prominent Part 2 Top Alert Banner: HR Requested Mobile Equipment & Personal Apps */}
          {(requestedMobileItems.length > 0 || personalAppsRequested) && (
            <div
              data-testid="it-part2-mobile-alert-banner"
              className="flex flex-wrap items-start justify-between gap-3 rounded-2xl border-l-4 border-amber-500 bg-amber-50/90 px-5 py-3.5 text-xs text-amber-950 shadow-xs ring-1 ring-amber-200"
            >
              <div className="flex items-start gap-3">
                <span className="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-xl bg-amber-500 text-white shadow-2xs">
                  <Smartphone className="h-4 w-4" />
                </span>
                <div className="space-y-1">
                  <p className="text-sm font-bold text-[#4C4256]">
                    HR Requested Mobile Equipment &amp; Personal Apps
                  </p>
                  <div className="flex flex-wrap items-center gap-2">
                    {requestedMobileItems.length > 0 && (
                      <span className="inline-flex items-center gap-1 rounded-full bg-indigo-100 px-2.5 py-0.5 text-[11px] font-bold text-indigo-900 ring-1 ring-indigo-300/60">
                        Mobile Hardware: {requestedMobileItems.join(', ')}
                      </span>
                    )}
                    {personalAppsRequested && (
                      <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83] px-2.5 py-0.5 text-[11px] font-bold text-white">
                        Personal Phone Apps: Outlook · Teams · Deltek
                      </span>
                    )}
                  </div>
                  {personalAppsRequested && (
                    <p className="text-xs text-amber-900">
                      <strong>Checklist Reminder:</strong> Coordinate personal phone setup for{' '}
                      <strong>Outlook, Microsoft Teams, and Deltek</strong> during Day-1 onboarding.
                    </p>
                  )}
                </div>
              </div>
              {mobileDevices.length === 0 && (
                <button
                  type="button"
                  onClick={() => addMobileDeviceRow('Phone')}
                  className="inline-flex items-center gap-1 rounded-lg bg-[#4C4256] px-3 py-1.5 text-[11px] font-bold text-white hover:bg-[#3d3546]"
                >
                  <Plus className="h-3.5 w-3.5" /> Add Cellular Asset
                </button>
              )}
            </div>
          )}

          {/* Part 2 Main 2-Column Workspace */}
          <div className="grid grid-cols-1 items-start gap-5 lg:grid-cols-12">
            {/* ======================= LEFT COLUMN: PART 2 CONTROLS ======================= */}
            <div className="space-y-4 lg:col-span-7">
              <div className="overflow-hidden rounded-2xl border border-[#536E83]/30 bg-white shadow-sm">
                {/* Part 2 KEITH Blue Banner Header + Back to Pending Queue */}
                <div className="flex flex-wrap items-center justify-between gap-3 bg-[#536E83] px-5 py-3.5 text-white">
                  <div className="flex items-center gap-3">
                    <button
                      type="button"
                      onClick={() => onSelectHandoffId(null)}
                      data-testid="back-to-pending-queue"
                      className="inline-flex items-center gap-1.5 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1.5 text-xs font-semibold text-white transition hover:bg-white/20"
                    >
                      <ArrowLeft className="h-3.5 w-3.5" />
                      Back to Pending Queue
                    </button>
                    <div className="h-5 w-px bg-white/20" aria-hidden="true" />
                    <div className="flex items-center gap-2">
                      <UserCheck className="h-5 w-5 shrink-0 text-[#A0DDCF]" />
                      <div>
                        <h3 className="text-sm font-bold leading-snug">
                          IT Completion &amp; Provisioning (Part 2) — {fullName}
                        </h3>
                        <p className="text-[11px] text-white/80">
                          HR Request by {selectedHandoff.submittedByName} ({selectedHandoff.submittedByEmail}) · Start:{' '}
                          {selectedHandoff.startDate || hr.startDate || 'TBD'}
                        </p>
                      </div>
                    </div>
                  </div>
                  {isStartingWithin48Hours(hr.startDate) && (
                    <span className="rounded-full bg-[#FC8473] px-2.5 py-0.5 text-[11px] font-bold text-white">
                      Starts Within 48h
                    </span>
                  )}
                </div>

                {/* 1. Enforced KEITH Email Alias & Collision Engine + Temp Password */}
                <div className="space-y-4 p-5">
                  <div>
                    <div className="mb-2 flex items-center justify-between gap-2">
                      <span className="text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                        1. Enforced KEITH Email Alias &amp; Collision Check
                      </span>
                      <button
                        type="button"
                        onClick={() => void runAliasCheck()}
                        disabled={aliasChecking}
                        className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#4C4256] hover:bg-gray-50"
                      >
                        <RotateCcw className={`h-3 w-3 ${aliasChecking ? 'animate-spin' : ''}`} />
                        Re-Check AD &amp; M365
                      </button>
                    </div>

                    <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">First Name</label>
                        <input
                          type="text"
                          value={hr.firstName}
                          onChange={(e) => setHr((p) => ({ ...p, firstName: e.target.value }))}
                          placeholder="First Name"
                          className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">Middle Name</label>
                        <input
                          type="text"
                          value={hr.middleName}
                          onChange={(e) => setHr((p) => ({ ...p, middleName: e.target.value }))}
                          placeholder="Optional"
                          className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">Last Name</label>
                        <input
                          type="text"
                          value={hr.lastName}
                          onChange={(e) => setHr((p) => ({ ...p, lastName: e.target.value }))}
                          placeholder="Last Name"
                          className="w-full rounded-lg border border-gray-300 px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                    </div>

                    {/* Assigned Alias Result Pill */}
                    <div className="mt-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <div>
                          <p className="text-[11px] font-semibold uppercase tracking-wide text-gray-500">
                            Assigned KEITH Email Address
                          </p>
                          <p className="font-mono text-sm font-bold text-[#4C4256]">
                            {effectiveEmail || 'Enter First & Last Name to compute'}
                          </p>
                        </div>
                        {effectiveEmail &&
                          (aliasChecking ? (
                            <span className="inline-flex items-center gap-1 rounded-full bg-gray-200 px-2.5 py-0.5 text-[11px] font-semibold text-gray-700">
                              <LoaderCircle className="h-3 w-3 animate-spin" /> Checking AD &amp; M365…
                            </span>
                          ) : aliasResult?.available ? (
                            <span className="inline-flex items-center gap-1 rounded-full bg-[#327864] px-2.5 py-0.5 text-[11px] font-semibold text-white">
                              <CircleCheck className="h-3.5 w-3.5" /> Available in AD &amp; M365
                            </span>
                          ) : (
                            <span className="inline-flex items-center gap-1 rounded-full bg-[#FC8473] px-2.5 py-0.5 text-[11px] font-bold text-white">
                              <CircleX className="h-3.5 w-3.5" /> Collision Detected
                            </span>
                          ))}
                      </div>

                      {aliasResult?.collisionDetected && (
                        <div
                          data-testid="alias-collision-alert"
                          className="mt-2.5 flex items-start gap-2 rounded-lg border border-[#FC8473] bg-[#FC8473]/15 px-3 py-2 text-xs font-semibold text-[#7f1d1d]"
                        >
                          <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0 text-[#FC8473]" />
                          <span>{aliasResult.collisionReason}</span>
                        </div>
                      )}
                    </div>

                    {/* Temp Password (IT Only) */}
                    <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-end">
                      <div className="flex-1">
                        <label
                          htmlFor={`${uid}-pwd`}
                          className="mb-1 flex items-center justify-between text-xs font-semibold text-[#4C4256]"
                        >
                          <span>Temporary Password (IT Only · 8–16 chars)</span>
                          <span
                            className={`rounded-full px-2 py-0.5 text-[10px] font-bold ${
                              passwordValid ? 'bg-[#A0DDCF] text-[#1f1b24]' : 'bg-[#FC8473] text-white'
                            }`}
                          >
                            {tempPassword.length} chars{passwordValid ? '' : ' · Same start/end digit (8–16)'}
                          </span>
                        </label>
                        <input
                          id={`${uid}-pwd`}
                          type="text"
                          value={tempPassword}
                          onChange={(e) => setTempPassword(e.target.value)}
                          className="w-full rounded-lg border border-gray-300 bg-white px-3 py-2 font-mono text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                      <button
                        type="button"
                        onClick={() => setTempPassword(generateKeithTempPassword())}
                        className="inline-flex items-center gap-1.5 rounded-lg bg-[#4C4256] px-3 py-2 text-xs font-semibold text-white hover:bg-[#3d3546]"
                      >
                        <KeyRound className="h-3.5 w-3.5" /> Generate
                      </button>
                      <button
                        type="button"
                        onClick={() => void copyPassword()}
                        className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
                      >
                        {copiedPwd ? (
                          <Check className="h-3.5 w-3.5 text-[#327864]" />
                        ) : (
                          <ClipboardCopy className="h-3.5 w-3.5" />
                        )}
                        {copiedPwd ? 'Copied' : 'Copy'}
                      </button>
                    </div>
                  </div>

                  {/* 2. License Tier & Dynamic Quest Out-of-Stock Automation */}
                  <div className="border-t border-gray-100 pt-4">
                    <div className="mb-2 flex items-center justify-between">
                      <span className="text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                        2. License Tier &amp; Dynamic Quest Out-of-Stock Automation
                      </span>
                      <span className="text-[11px] text-gray-500">
                        {isOptionsLive ? (
                          <>
                            Std: <strong>{options.licenses.businessStandard.available}</strong> · Phone:{' '}
                            <strong>{options.licenses.teamsPhone.available}</strong> · Basic:{' '}
                            <strong>{options.licenses.businessBasic.available}</strong> avail
                          </>
                        ) : optionsStatus === 'error' ? (
                          <span className="font-semibold text-amber-700">Live seat sync unavailable</span>
                        ) : (
                          <span>Loading live seats…</span>
                        )}
                      </span>
                    </div>

                    <div className="space-y-2">
                      {(
                        [
                          {
                            value: 'StandardAndPhone' as const,
                            label: 'Standard & Phone System (AD + M365 + Teams Voice)',
                            avail: options.licenses.bundles.StandardAndPhone.available,
                          },
                          {
                            value: 'BusinessStandard' as const,
                            label: 'Business Standard Only (AD + M365, No Teams Phone)',
                            avail: options.licenses.bundles.BusinessStandard.available,
                          },
                          {
                            value: 'BusinessBasic' as const,
                            label: 'Business Basic (Mobile / Cloud-Only Entra Account)',
                            avail: options.licenses.bundles.BusinessBasic.available,
                          },
                        ]
                      ).map((tier) => {
                        const active = licenseBundle === tier.value;
                        const oos = isOptionsLive && tier.avail <= 0;
                        return (
                          <label
                            key={tier.value}
                            className={`flex cursor-pointer items-center justify-between gap-3 rounded-xl border p-3 text-xs transition ${
                              active
                                ? 'border-[#327864] bg-[#327864]/5 ring-1 ring-[#327864]/40'
                                : 'border-gray-200 bg-white hover:border-gray-300'
                            }`}
                          >
                            <span className="flex items-center gap-2.5 font-semibold text-[#1f1b24]">
                              <input
                                type="radio"
                                name={`${uid}-tier`}
                                checked={active}
                                onChange={() => setLicenseBundle(tier.value)}
                                className="h-4 w-4 accent-[#327864]"
                              />
                              {tier.label}
                            </span>
                            <span
                              className={`rounded-full px-2.5 py-0.5 text-[11px] font-bold ${
                                !isOptionsLive
                                  ? 'bg-gray-100 text-gray-500'
                                  : oos
                                    ? 'bg-[#FC8473] text-white'
                                    : 'bg-[#A0DDCF]/60 text-[#1f1b24]'
                              }`}
                            >
                              {!isOptionsLive
                                ? optionsStatus === 'error'
                                  ? 'Sync Unavailable'
                                  : 'Loading…'
                                : oos
                                  ? '0 Available (Out of Stock)'
                                  : `${tier.avail} Available`}
                            </span>
                          </label>
                        );
                      })}
                    </div>

                    <label className="mt-2.5 flex cursor-pointer items-center gap-2 text-xs font-semibold text-[#4C4256]">
                      <input
                        type="checkbox"
                        checked={forceDqLicensePurchase}
                        onChange={(e) => setForceDqLicensePurchase(e.target.checked)}
                        className="h-4 w-4 rounded accent-[#FC8473]"
                      />
                      Request Dynamic Quest (helpdesk@dynamicquest.com) to purchase &amp; assign missing license(s)
                    </label>

                    {needsDqLicensePurchase && (
                      <div className="mt-2 rounded-xl border-l-4 border-[#FC8473] bg-[#FC8473]/15 px-3.5 py-2.5 text-xs text-[#7f1d1d]">
                        <strong>Out-of-Stock Automation Active:</strong> License procurement instructions will be
                        injected into <strong>Section 1</strong> of the Dynamic Quest report and the background watcher
                        will finish assignment automatically.
                      </div>
                    )}
                  </div>

                  {/* 3. Teams Operator Connect Phone & Signature Cell Phone (IT Only) */}
                  <div className="border-t border-gray-100 pt-4">
                    <span className="mb-2 block text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                      3. Teams Operator Connect Phone &amp; Signature Cell Phone (IT Only)
                    </span>

                    {licenseBundle === 'StandardAndPhone' ? (
                      <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                        <div>
                          <select
                            value={teamsPhoneNumber}
                            onChange={(e) => setTeamsPhoneNumber(e.target.value)}
                            data-testid="it-unassigned-teams-phone-select"
                            className="w-full rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                          >
                            <option value="">— Select Unassigned Teams Number —</option>
                            {options.phones.unassigned.map((p) => (
                              <option key={p.telephoneNumber} value={p.telephoneNumber}>
                                {p.formatted} — {p.city} ({p.telephoneNumber})
                              </option>
                            ))}
                          </select>
                        </div>
                        <div>
                          <div className="relative">
                            <Phone className="pointer-events-none absolute left-2.5 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                            <input
                              type="text"
                              value={teamsPhoneNumber}
                              onChange={(e) => setTeamsPhoneNumber(e.target.value)}
                              placeholder="E.164 override (e.g. +19547511874)"
                              className="w-full rounded-lg border border-gray-300 py-2 pl-8 pr-3 font-mono text-xs focus:border-[#327864] focus:outline-none"
                            />
                          </div>
                          {isProtectedOfficePhoneSelected ? (
                            <p className="mt-1 text-[11px] font-bold text-[#FC8473]">
                              Protected KEITH main office number — cannot be assigned to a user.
                            </p>
                          ) : assignedPhoneCollision ? (
                            <p className="mt-1 text-[11px] font-bold text-[#FC8473]">
                              Already assigned to{' '}
                              {assignedPhoneCollision.assignedTo || assignedPhoneCollision.assignedEmail}
                            </p>
                          ) : normalizedPhone ? (
                            <p className="mt-1 flex items-center gap-1 text-[11px] font-semibold text-[#327864]">
                              <PhoneCall className="h-3 w-3" /> Unassigned &amp; ready for assignment
                            </p>
                          ) : null}
                        </div>
                      </div>
                    ) : (
                      <p className="rounded-lg border border-dashed border-gray-200 bg-gray-50 px-3 py-2 text-xs text-gray-500">
                        Teams Phone assignment is skipped for {formatLicenseTierLabel(licenseBundle)}.
                      </p>
                    )}

                    <div className="mt-3 rounded-xl border border-gray-200 bg-white p-3">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <label className="flex items-center gap-1.5 text-[11px] font-bold uppercase text-[#4C4256]">
                          <Smartphone className="h-3.5 w-3.5 text-[#327864]" />
                          Signature Cell Phone — Optional (954.xxx.xxxx)
                        </label>
                        <span className="rounded-full bg-[#327864]/12 px-2.5 py-0.5 text-[10.5px] font-bold text-[#327864]">
                          Syncs to M365 & CodeTwo Signature
                        </span>
                      </div>
                      <div className="mt-1.5 flex flex-wrap items-center gap-2">
                        <input
                          type="text"
                          value={cellPhone}
                          onChange={(e) => setCellPhone(formatCellPhoneDot(e.target.value))}
                          placeholder="Leave blank to omit Mobile line from signature"
                          className="w-full rounded-lg border border-gray-300 px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none sm:w-72"
                        />
                        {(() => {
                          const issuedPhone = sanitizedMobileDevices.find(
                            (d) => d.deviceType === 'Phone' && d.phoneNumber.trim(),
                          )?.phoneNumber;
                          const formattedIssued = issuedPhone ? formatCellPhoneDot(issuedPhone) : '';
                          if (!formattedIssued || formattedIssued === cellPhone.trim()) return null;
                          return (
                            <button
                              type="button"
                              onClick={() => setCellPhone(formattedIssued)}
                              className="rounded-lg border border-[#327864]/40 bg-[#327864]/10 px-2.5 py-1.5 text-[11px] font-bold text-[#327864] hover:bg-[#327864]/20"
                            >
                              Use Issued KEITH Phone ({formattedIssued})
                            </button>
                          );
                        })()}
                      </div>
                      <p className="mt-1.5 text-[11px] text-gray-500">
                        Prints as <strong>Mobile:</strong> on the employee’s CodeTwo email signature (via Entra ID{' '}
                        <code className="font-mono">MobilePhone</code>). Only enter a KEITH-issued cell or an employee-approved personal cell — leave blank if they do not want a cell number on external emails.
                      </p>
                    </div>

                    {/* Mobile & Cellular Device Assets (IT Inventory) */}
                    <div
                      data-testid="it-mobile-assets-section"
                      className="mt-4 rounded-xl border border-[#536E83]/25 bg-[#F8FAFC] p-3.5"
                    >
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <div>
                          <span className="flex items-center gap-1.5 text-xs font-bold text-[#4C4256]">
                            <Smartphone className="h-4 w-4 text-[#536E83]" />
                            Mobile &amp; Cellular Device Assets (IT Inventory)
                          </span>
                          <p className="text-[11px] text-gray-500">
                            {mobileDevices.length > 0
                              ? 'Capture carrier phone number, SIM (ICCID), IMEI, manufacturer, and model for assigned mobile equipment.'
                              : 'No cellular devices requested by HR. Add an asset if IT is issuing a company phone, tablet, or hot spot.'}
                          </p>
                        </div>
                        <button
                          type="button"
                          onClick={() => addMobileDeviceRow('Phone')}
                          data-testid="add-mobile-asset-btn"
                          className="inline-flex items-center gap-1 rounded-lg border border-[#327864]/40 bg-white px-2.5 py-1.5 text-[11px] font-bold text-[#327864] transition hover:bg-[#327864] hover:text-white"
                        >
                          <Plus className="h-3.5 w-3.5" /> + Add Cellular / Mobile Asset
                        </button>
                      </div>

                      {mobileDevices.length > 0 && (
                        <div className="mt-3 space-y-2.5">
                          {mobileDevices.map((dev, idx) => (
                            <div
                              key={dev.id || idx}
                              data-testid={`mobile-asset-row-${idx}`}
                              className="rounded-xl border border-gray-200 bg-white p-3 shadow-2xs"
                            >
                              <div className="mb-2 flex items-center justify-between gap-2">
                                <span className="text-[11px] font-bold uppercase tracking-wide text-[#536E83]">
                                  Asset #{idx + 1} · {dev.deviceType}
                                </span>
                                <button
                                  type="button"
                                  onClick={() => removeMobileDeviceRow(idx)}
                                  aria-label={`Remove asset ${idx + 1}`}
                                  title="Remove device row"
                                  className="inline-flex h-6 w-6 items-center justify-center rounded-md text-gray-400 transition hover:bg-red-50 hover:text-red-600"
                                >
                                  <X className="h-3.5 w-3.5" />
                                </button>
                              </div>

                              <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-2 lg:grid-cols-3">
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    Device Type
                                  </label>
                                  <select
                                    value={dev.deviceType}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, {
                                        deviceType: e.target.value as MobileDeviceType,
                                      })
                                    }
                                    className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                                  >
                                    {MOBILE_DEVICE_TYPES.map((t) => (
                                      <option key={t} value={t}>
                                        {t}
                                      </option>
                                    ))}
                                  </select>
                                </div>
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    Phone Number
                                  </label>
                                  <input
                                    type="text"
                                    value={dev.phoneNumber}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, { phoneNumber: e.target.value })
                                    }
                                    placeholder="e.g. 954-555-0192"
                                    className="w-full rounded-lg border border-gray-300 px-2.5 py-1.5 font-mono text-xs focus:border-[#327864] focus:outline-none"
                                  />
                                </div>
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    SIM Number (ICCID)
                                  </label>
                                  <input
                                    type="text"
                                    value={dev.simNumber}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, { simNumber: e.target.value })
                                    }
                                    placeholder="8914800000…"
                                    className="w-full rounded-lg border border-gray-300 px-2.5 py-1.5 font-mono text-xs focus:border-[#327864] focus:outline-none"
                                  />
                                </div>
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    IMEI
                                  </label>
                                  <input
                                    type="text"
                                    value={dev.imei}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, { imei: e.target.value })
                                    }
                                    placeholder="35xxxxxxxxxxxxx"
                                    className="w-full rounded-lg border border-gray-300 px-2.5 py-1.5 font-mono text-xs focus:border-[#327864] focus:outline-none"
                                  />
                                </div>
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    Manufacturer
                                  </label>
                                  <input
                                    type="text"
                                    value={dev.manufacturer}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, { manufacturer: e.target.value })
                                    }
                                    placeholder="e.g. Apple, Samsung, Inseego"
                                    className="w-full rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                                  />
                                </div>
                                <div>
                                  <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                                    Model
                                  </label>
                                  <input
                                    type="text"
                                    value={dev.model}
                                    onChange={(e) =>
                                      updateMobileDeviceRow(idx, { model: e.target.value })
                                    }
                                    placeholder="e.g. iPhone 16, iPad Air, MiFi X Pro"
                                    className="w-full rounded-lg border border-gray-300 px-2.5 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                                  />
                                </div>
                              </div>
                            </div>
                          ))}
                        </div>
                      )}
                    </div>
                  </div>

                  {/* 4. Editable HR Summary & Groups (With "All Site Staff" Pre-Checked) */}
                  <div className="space-y-3 border-t border-gray-100 pt-4">
                    <span className="block text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                      4. Editable HR Intake Details &amp; Access Groups
                    </span>

                    <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">Title</label>
                        <input
                          type="text"
                          value={hr.professionalTitle}
                          onChange={(e) => setHr((p) => ({ ...p, professionalTitle: e.target.value }))}
                          className="w-full rounded-lg border border-gray-300 px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                      <div>
                        <label className="mb-1 flex items-center gap-1 text-[11px] font-semibold uppercase text-gray-500">
                          <Award className="h-3.5 w-3.5 text-[#327864]" /> Certifications (AD -Fax)
                        </label>
                        <div className="flex flex-wrap gap-1">
                          {CERTIFICATION_ACRONYMS.map((c) => {
                            const on = hr.certifications.includes(c);
                            return (
                              <button
                                key={c}
                                type="button"
                                onClick={() =>
                                  setHr((p) => ({
                                    ...p,
                                    certifications: on
                                      ? p.certifications.filter((x) => x !== c)
                                      : [...p.certifications, c],
                                  }))
                                }
                                className={`rounded-full px-2 py-0.5 text-[11px] font-bold ${
                                  on ? 'bg-[#327864] text-white' : 'border border-gray-300 text-gray-600'
                                }`}
                              >
                                {c}
                              </button>
                            );
                          })}
                          <input
                            type="text"
                            value={hr.certificationCustomText}
                            onChange={(e) => setHr((p) => ({ ...p, certificationCustomText: e.target.value }))}
                            placeholder="Other…"
                            className="w-24 rounded border border-gray-300 px-2 py-0.5 text-[11px]"
                          />
                        </div>
                      </div>
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">
                          Employment Type
                        </label>
                        <select
                          value={hr.employmentType}
                          onChange={(e) => setHr((p) => ({ ...p, employmentType: e.target.value as EmploymentType }))}
                          className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs"
                        >
                          {EMPLOYMENT_TYPE_OPTIONS.map((t) => (
                            <option key={t} value={t}>
                              {t}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">
                          HR Orientation
                        </label>
                        <select
                          value={hr.orientationMode}
                          onChange={(e) => setHr((p) => ({ ...p, orientationMode: e.target.value as OrientationMode }))}
                          className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs"
                        >
                          {ORIENTATION_MODE_OPTIONS.map((m) => (
                            <option key={m} value={m}>
                              {m}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div className="sm:col-span-2">
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">
                          Orientation / Transition Note
                        </label>
                        <input
                          type="text"
                          value={hr.transitionNotes}
                          onChange={(e) => setHr((p) => ({ ...p, transitionNotes: e.target.value }))}
                          placeholder="Optional transition or virtual orientation note…"
                          className="w-full rounded-lg border border-gray-300 px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                      <div>
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-gray-500">
                          Department
                        </label>
                        <select
                          value={hr.department}
                          onChange={(e) => setHr((p) => ({ ...p, department: e.target.value }))}
                          className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs"
                        >
                          {PORTAL_DEPARTMENTS.map((d) => (
                            <option key={d} value={d}>
                              {d}
                            </option>
                          ))}
                        </select>
                      </div>
                      <div>
                        <label className="mb-1 flex items-center gap-1 text-[11px] font-semibold uppercase text-gray-500">
                          <MapPin className="h-3 w-3 text-[#536E83]" /> Location
                        </label>
                        <select
                          value={hr.location}
                          onChange={(e) => setHr((p) => ({ ...p, location: e.target.value }))}
                          className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs"
                        >
                          {PORTAL_LOCATIONS.map((l) => (
                            <option key={l} value={l}>
                              {l}
                            </option>
                          ))}
                        </select>
                      </div>
                    </div>

                    {(hr.location === 'Remote' || hr.location === 'Other') && (
                      <div className="sm:w-72">
                        <label className="mb-1 block text-[11px] font-semibold uppercase text-[#536E83]">
                          Remote Site
                        </label>
                        <select
                          value={hr.remoteLocation}
                          onChange={(e) => setHr((p) => ({ ...p, remoteLocation: e.target.value }))}
                          className="w-full rounded-lg border border-[#536E83]/40 bg-white px-2.5 py-1.5 text-xs"
                        >
                          <option value="">— Select —</option>
                          {PORTAL_REMOTE_LOCATIONS.map((rl) => (
                            <option key={rl} value={rl}>
                              {rl}
                            </option>
                          ))}
                        </select>
                      </div>
                    )}

                    <div className="grid grid-cols-1 gap-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3 sm:grid-cols-2">
                      <div>
                        <span className="mb-1.5 block text-[11px] font-semibold uppercase text-[#4C4256]">
                          Will KEITH Provide a Computer?
                        </span>
                        <div className="inline-flex rounded-lg bg-white p-0.5 ring-1 ring-gray-200">
                          {(['Yes', 'No', 'Other'] as const).map((opt) => (
                            <button
                              key={opt}
                              type="button"
                              onClick={() =>
                                setHr((p) =>
                                  opt === 'No'
                                    ? {
                                        ...p,
                                        provideComputer: 'No',
                                        provideComputerOtherText: '',
                                        provideRemoteWorkstation: 'No',
                                        provideRemoteWorkstationOtherText: '',
                                        excludeFromKnowBe4: true,
                                      }
                                    : {
                                        ...p,
                                        provideComputer: opt,
                                        excludeFromKnowBe4: p.provideComputer === 'No' ? false : p.excludeFromKnowBe4,
                                      },
                                )
                              }
                              className={`rounded-md px-3 py-1 text-xs font-semibold transition ${
                                hr.provideComputer === opt
                                  ? 'bg-[#327864] text-white shadow-2xs'
                                  : 'text-gray-600 hover:text-[#4C4256]'
                              }`}
                            >
                              {opt}
                            </button>
                          ))}
                        </div>
                        {isNoComputer && (
                          <p className="mt-1.5 text-[11px] font-semibold text-[#327864]">
                            Cloud-Only M365 Mode: No Windows AD, no Duo MFA, KB4 excluded.
                          </p>
                        )}
                      </div>

                      <div>
                        <span className="mb-1.5 block text-[11px] font-semibold uppercase text-[#4C4256]">
                          Remote Workstation <span className="font-normal normal-case text-gray-400">(Dock / Monitors)</span>
                        </span>
                        <div className={`inline-flex rounded-lg bg-white p-0.5 ring-1 ring-gray-200 ${isNoComputer ? 'opacity-60' : ''}`}>
                          {(['Yes', 'No', 'Other'] as const).map((opt) => (
                            <button
                              key={opt}
                              type="button"
                              disabled={isNoComputer}
                              onClick={() => setHr((p) => ({ ...p, provideRemoteWorkstation: opt }))}
                              className={`rounded-md px-3 py-1 text-xs font-semibold transition ${
                                hr.provideRemoteWorkstation === opt
                                  ? 'bg-[#327864] text-white shadow-2xs'
                                  : 'text-gray-600 hover:text-[#4C4256]'
                              } ${isNoComputer ? 'cursor-not-allowed' : ''}`}
                            >
                              {opt}
                            </button>
                          ))}
                        </div>
                        {isNoComputer && (
                          <p className="mt-1.5 text-[11px] text-gray-500">
                            Locked to No (requires a KEITH computer).
                          </p>
                        )}
                      </div>
                    </div>

                    {showShippingBox && (
                      <div className="flex items-start gap-2 rounded-xl border-l-4 border-[#536E83] bg-[#536E83]/10 px-3.5 py-2.5 text-xs text-[#1f1b24]">
                        <Truck className="mt-0.5 h-4 w-4 shrink-0 text-[#536E83]" />
                        <div>
                          <span className="font-bold text-[#536E83]">Equipment Shipping Logistics:</span> Computer:{' '}
                          <strong>{hr.provideComputer}</strong> · Remote Workstation:{' '}
                          <strong>{hr.provideRemoteWorkstation}</strong> · Ship To:{' '}
                          <strong>{hr.shippingAddress}</strong>
                        </div>
                      </div>
                    )}

                    {/* M365 Groups (All Site Staff pre-checked in Part 2 + strictly filtered 20 options) */}
                    <div>
                      <div className="mb-1.5 flex items-center justify-between">
                        <span className="flex items-center gap-1 text-[11px] font-semibold uppercase text-gray-500">
                          <Building2 className="h-3.5 w-3.5 text-[#327864]" /> M365 Groups
                        </span>
                        <label className="flex cursor-pointer items-center gap-1.5 text-[11px] font-bold text-[#327864]">
                          <input
                            type="checkbox"
                            checked={includeAllSiteStaff}
                            onChange={(e) => setIncludeAllSiteStaff(e.target.checked)}
                            className="h-3.5 w-3.5 accent-[#327864]"
                          />
                          Auto-Include &ldquo;All Site Staff&rdquo;
                        </label>
                      </div>
                      <div className="flex flex-wrap gap-1.5">
                        {ONBOARD_M365_GROUPS.map((grp) => {
                          const on = hr.m365Groups.includes(grp);
                          return (
                            <button
                              key={grp}
                              type="button"
                              onClick={() =>
                                setHr((p) => ({
                                  ...p,
                                  m365Groups: on ? p.m365Groups.filter((g) => g !== grp) : [...p.m365Groups, grp],
                                }))
                              }
                              className={`rounded-full border px-2.5 py-1 text-[11px] font-semibold transition ${
                                on
                                  ? 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24]'
                                  : 'border-gray-200 bg-white text-gray-600'
                              }`}
                            >
                              {on && <Check className="mr-1 inline h-3 w-3 text-[#327864]" />}
                              {grp}
                            </button>
                          );
                        })}
                      </div>
                    </div>

                    {/* Strictly 5 Distribution Lists */}
                    <div>
                      <span className="mb-1.5 flex items-center gap-1 text-[11px] font-semibold uppercase text-gray-500">
                        <Users className="h-3.5 w-3.5 text-[#327864]" /> Distribution Lists (5 Allowed)
                      </span>
                      <div className="flex flex-wrap gap-1.5">
                        {ONBOARD_DISTRIBUTION_LISTS.map((dl) => {
                          const on = hr.distributionLists.includes(dl);
                          return (
                            <button
                              key={dl}
                              type="button"
                              onClick={() =>
                                setHr((p) => ({
                                  ...p,
                                  distributionLists: on
                                    ? p.distributionLists.filter((d) => d !== dl)
                                    : [...p.distributionLists, dl],
                                }))
                              }
                              className={`rounded-full border px-2.5 py-1 text-[11px] font-semibold transition ${
                                on
                                  ? 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24]'
                                  : 'border-gray-200 bg-white text-gray-600'
                              }`}
                            >
                              {on && <Check className="mr-1 inline h-3 w-3 text-[#327864]" />}
                              {dl}
                            </button>
                          );
                        })}
                      </div>
                    </div>

                    {/* Network Drive Access (Optional — AD GPO, Internal IT + Teams Only) */}
                    <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3.5 space-y-2.5">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <span className="flex items-center gap-1.5 text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                          <Layers className="h-3.5 w-3.5 text-[#327864]" /> Network Drive Access (Optional · AD GPO)
                        </span>
                        <label className={`inline-flex items-center gap-1.5 text-[11px] font-semibold text-[#4C4256] ${isCloudOnlyUser ? 'cursor-not-allowed opacity-60' : 'cursor-pointer'}`}>
                          <input
                            type="checkbox"
                            disabled={isCloudOnlyUser}
                            checked={isCloudOnlyUser ? true : Boolean(hr.noAdditionalDriveAccess)}
                            onChange={(e) => {
                              const checked = e.target.checked;
                              setHr((p) => ({
                                ...p,
                                noAdditionalDriveAccess: checked,
                                requestedDrives: checked ? [] : (p.requestedDrives ?? []),
                                itDriveApprovalConfirmed: checked ? false : Boolean(p.itDriveApprovalConfirmed),
                              }));
                            }}
                            className="h-3.5 w-3.5 rounded accent-[#327864]"
                          />
                          <span>No additional drive access needed</span>
                        </label>
                      </div>

                      {isCloudOnlyUser ? (
                        <div className="rounded-lg border border-slate-200 bg-white px-3 py-2 text-[11.5px] text-slate-600">
                          Cloud-Only account (Business Basic / No Computer): on-prem <code>\\KEITH-FS01</code> drive groups will be automatically skipped in Step 7.
                        </div>
                      ) : (
                        <div className={hr.noAdditionalDriveAccess ? 'pointer-events-none opacity-45 space-y-2' : 'space-y-2'}>
                          <div className="flex flex-wrap gap-1.5">
                            {ONBOARD_DRIVE_ACCESS_OPTIONS.map((drv) => {
                              const on = (hr.requestedDrives ?? []).includes(drv.adGroup);
                              return (
                                <button
                                  key={drv.id}
                                  type="button"
                                  disabled={Boolean(hr.noAdditionalDriveAccess)}
                                  onClick={() =>
                                    setHr((p) => {
                                      const cur = p.requestedDrives ?? [];
                                      const next = on ? cur.filter((g) => g !== drv.adGroup) : [...cur, drv.adGroup];
                                      const stillRestricted = ONBOARD_DRIVE_ACCESS_OPTIONS.some(
                                        (o) => o.approvalRequired && next.includes(o.adGroup),
                                      );
                                      return {
                                        ...p,
                                        noAdditionalDriveAccess: false,
                                        requestedDrives: next,
                                        itDriveApprovalConfirmed: stillRestricted ? Boolean(p.itDriveApprovalConfirmed) : false,
                                      };
                                    })
                                  }
                                  className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-1 text-[11px] font-semibold transition ${
                                    on
                                      ? drv.approvalRequired
                                        ? 'border-amber-500 bg-amber-100 text-amber-950'
                                        : 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24]'
                                      : drv.approvalRequired
                                        ? 'border-amber-200 bg-white text-gray-700 hover:border-amber-400'
                                        : 'border-gray-200 bg-white text-gray-600 hover:border-[#327864]/50'
                                  }`}
                                >
                                  {on && <Check className={`h-3 w-3 ${drv.approvalRequired ? 'text-amber-700' : 'text-[#327864]'}`} />}
                                  {drv.approvalRequired && !on && <Lock className="h-3 w-3 text-amber-600" />}
                                  <span className="font-mono font-bold">{drv.letter}</span>
                                  <span>{drv.label}</span>
                                </button>
                              );
                            })}
                          </div>

                          {!hr.noAdditionalDriveAccess &&
                            ONBOARD_DRIVE_ACCESS_OPTIONS.some(
                              (d) => d.approvalRequired && (hr.requestedDrives ?? []).includes(d.adGroup),
                            ) && (
                              <div className="rounded-lg border border-amber-300 bg-amber-50 p-3 space-y-2">
                                <div className="flex flex-wrap items-center justify-between gap-2 text-[11.5px] font-bold text-amber-900">
                                  <span className="inline-flex items-center gap-1">
                                    <AlertTriangle className="h-3.5 w-3.5 text-amber-700" />
                                    Restricted Drive(s) Selected — IT Confirmation Required
                                  </span>
                                  {hr.restrictedDrivesConfirmed && (
                                    <span className="rounded-full bg-amber-200/80 px-2 py-0.5 text-[10px] font-bold text-amber-950">
                                      HR Confirmed Request
                                    </span>
                                  )}
                                </div>
                                <ul className="list-disc pl-4 text-[11px] text-amber-900 space-y-0.5">
                                  {ONBOARD_DRIVE_ACCESS_OPTIONS.filter(
                                    (d) => d.approvalRequired && (hr.requestedDrives ?? []).includes(d.adGroup),
                                  ).map((d) => (
                                    <li key={d.id}>
                                      <strong>{d.letter} {d.label}:</strong> {d.approvalNote}
                                    </li>
                                  ))}
                                </ul>
                                <input
                                  type="text"
                                  value={hr.driveAccessApprovalNote ?? ''}
                                  onChange={(e) => setHr((p) => ({ ...p, driveAccessApprovalNote: e.target.value }))}
                                  placeholder="Approved by / ticket reference (logged to DriveAccess-Audit.csv)..."
                                  className="w-full rounded-lg border border-amber-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                                />
                                <label className="flex cursor-pointer items-start gap-2 text-[11.5px] font-semibold text-amber-950">
                                  <input
                                    type="checkbox"
                                    checked={Boolean(hr.itDriveApprovalConfirmed)}
                                    onChange={(e) => setHr((p) => ({ ...p, itDriveApprovalConfirmed: e.target.checked }))}
                                    className="mt-0.5 h-4 w-4 rounded accent-[#327864]"
                                  />
                                  <span>IT Sign-Off: I have verified approval for the restricted drive(s) above and authorize AD group assignment.</span>
                                </label>
                              </div>
                            )}
                        </div>
                      )}
                    </div>
                    <label className={`flex items-center gap-2 text-xs font-semibold text-[#4C4256] ${isNoComputer ? 'cursor-not-allowed' : 'cursor-pointer'}`}>
                      <input
                        type="checkbox"
                        checked={isNoComputer ? true : hr.excludeFromKnowBe4}
                        disabled={isNoComputer}
                        onChange={(e) => setHr((p) => ({ ...p, excludeFromKnowBe4: e.target.checked }))}
                        className="h-4 w-4 rounded accent-[#327864]"
                      />
                      <span>
                        Exclude from KnowBe4 (Target: <code className="font-mono">{targetOu}</code>)
                        {isNoComputer && (
                          <span className="ml-1.5 rounded-full bg-[#327864]/15 px-2 py-0.5 text-[10.5px] font-bold text-[#327864]">
                            Auto-excluded (No Computer)
                          </span>
                        )}
                      </span>
                    </label>
                  </div>

                  {/* 5. Execution Timing */}
                  <div className="border-t border-gray-100 pt-4">
                    <span className="mb-2 block text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                      5. Provisioning Timing
                    </span>
                    <div className="flex flex-wrap gap-2">
                      <button
                        type="button"
                        onClick={() => setExecutionMode('Immediate')}
                        className={`inline-flex items-center gap-1.5 rounded-lg border px-4 py-2 text-xs font-semibold ${
                          executionMode === 'Immediate'
                            ? 'border-[#327864] bg-[#327864] text-white'
                            : 'border-gray-200 bg-white text-gray-600'
                        }`}
                      >
                        <Zap className="h-3.5 w-3.5" /> Provision Immediately
                      </button>
                      <button
                        type="button"
                        onClick={() => setExecutionMode('Scheduled')}
                        className={`inline-flex items-center gap-1.5 rounded-lg border px-4 py-2 text-xs font-semibold ${
                          executionMode === 'Scheduled'
                            ? 'border-[#536E83] bg-[#536E83] text-white'
                            : 'border-gray-200 bg-white text-gray-600'
                        }`}
                      >
                        <CalendarClock className="h-3.5 w-3.5" /> Schedule Future Run
                      </button>
                    </div>
                    {executionMode === 'Scheduled' && (
                      <input
                        type="datetime-local"
                        value={scheduledTime}
                        onChange={(e) => setScheduledTime(e.target.value)}
                        className="mt-2.5 rounded-lg border border-gray-300 px-3 py-1.5 text-xs sm:w-64"
                      />
                    )}
                  </div>

                  {/* 6. Automated 1st Day Calendar Invite (IT@keithteam.com) */}
                  <div
                    data-testid="it-first-day-calendar-card"
                    className="border-t border-gray-100 pt-4"
                  >
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <div className="flex items-center gap-2">
                        <CalendarPlus className="h-4 w-4 text-[#327864]" />
                        <span className="text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                          6. 1st Day Calendar Invite (IT@keithteam.com)
                        </span>
                        {calRosterLoading ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-gray-100 px-2 py-0.5 text-[10px] font-semibold text-gray-600">
                            <LoaderCircle className="h-3 w-3 animate-spin" /> Syncing AD Roster…
                          </span>
                        ) : graphCalendarPermissionReady === true ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-[#327864]/15 px-2 py-0.5 text-[10px] font-bold text-[#327864]">
                            <ShieldCheck className="h-3 w-3" /> Graph Ready
                          </span>
                        ) : graphCalendarPermissionReady === false ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-800">
                            <AlertTriangle className="h-3 w-3" /> Consent Needed
                          </span>
                        ) : null}
                      </div>

                      <label className="inline-flex cursor-pointer items-center gap-2 rounded-lg border border-gray-200 bg-[#F8FAFC] px-2.5 py-1 text-xs font-semibold text-[#4C4256]">
                        <input
                          type="checkbox"
                          checked={calEnabled}
                          onChange={(e) => setCalEnabled(e.target.checked)}
                          data-testid="calendar-invite-enabled-toggle"
                          className="h-3.5 w-3.5 rounded accent-[#327864]"
                        />
                        Send 1st Day Invite
                      </label>
                    </div>

                    {calEnabled && (
                      <div className="mt-3 space-y-3 rounded-xl border border-[#327864]/25 bg-[#F8FAFC] p-3.5">
                        {graphCalendarPermissionReady === false && (
                          <div
                            data-testid="calendar-graph-permission-banner"
                            className="flex items-start gap-2 rounded-lg border border-amber-300 bg-amber-50 px-3 py-2 text-xs text-amber-950"
                          >
                            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-amber-600" />
                            <span>
                              <strong>Entra ID Admin Consent Required:</strong> Application permission{' '}
                              <code className="rounded bg-amber-100 px-1 font-mono text-[11px]">
                                Calendars.ReadWrite
                              </code>{' '}
                              is not yet present in the Graph app token. Live calendar posting will be skipped non-fatally until consent is granted in Entra ID.
                            </span>
                          </div>
                        )}

                        {effectiveRunMode === 'DryRun' && (
                          <div
                            data-testid="calendar-dryrun-safety-box"
                            className="rounded-lg border border-amber-300/80 bg-amber-50/90 px-3 py-2.5 text-xs text-amber-950"
                          >
                            <p className="flex items-center gap-1.5 font-semibold text-amber-900">
                              <FlaskConical className="h-3.5 w-3.5 shrink-0 text-amber-600" />
                              Dry-Run Safety Active: VPs/EVPs, HR, and managers will NEVER receive calendar invites during Dry-Run.
                            </p>
                            <label className="mt-2 flex cursor-pointer items-center gap-2 font-bold text-[#4C4256]">
                              <input
                                type="checkbox"
                                checked={calDryRunSendToSelf}
                                onChange={(e) => setCalDryRunSendToSelf(e.target.checked)}
                                data-testid="calendar-dryrun-send-to-self"
                                className="h-3.5 w-3.5 rounded accent-amber-600"
                              />
                              <span>
                                Send [DRY-RUN] test invite ONLY to my mailbox (
                                <code className="font-mono text-[11px]">{currentUser.email}</code>)
                              </span>
                            </label>
                          </div>
                        )}

                        {/* Subject */}
                        <div>
                          <div className="mb-1 flex items-center justify-between">
                            <label className="text-[11px] font-semibold uppercase text-gray-500">
                              Calendar Event Subject
                            </label>
                            <span className="text-[10.5px] text-gray-400">
                              Editable (e.g. remove parenthetical tag anytime)
                            </span>
                          </div>
                          <input
                            type="text"
                            value={calSubject}
                            onChange={(e) => {
                              setCalSubjectTouched(true);
                              setCalSubject(e.target.value);
                            }}
                            data-testid="calendar-subject-input"
                            placeholder="First Last 1st day (FULL TIME) - Job Title"
                            className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                          />
                        </div>

                        {/* Date, Start Time, End Time, Location */}
                        <div className="grid grid-cols-1 gap-2.5 sm:grid-cols-4">
                          <div>
                            <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                              Start Date
                            </label>
                            <input
                              type="date"
                              value={calDate}
                              onChange={(e) => setCalDate(e.target.value)}
                              className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                            />
                          </div>
                          <div>
                            <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                              Start (ET)
                            </label>
                            <input
                              type="time"
                              value={calStartTime}
                              onChange={(e) => setCalStartTime(e.target.value)}
                              className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                            />
                          </div>
                          <div>
                            <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                              End (ET)
                            </label>
                            <input
                              type="time"
                              value={calEndTime}
                              onChange={(e) => setCalEndTime(e.target.value)}
                              className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                            />
                          </div>
                          <div>
                            <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                              Location
                            </label>
                            <input
                              type="text"
                              value={calLocation}
                              onChange={(e) => {
                                setCalLocationTouched(true);
                                setCalLocation(e.target.value);
                              }}
                              placeholder="Office / Remote"
                              className="w-full rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                            />
                          </div>
                        </div>

                        {/* Notes Preview / Override */}
                        <div>
                          <label className="mb-1 block text-[10.5px] font-semibold uppercase text-gray-500">
                            Invite Body Notes Preview / Override
                          </label>
                          <textarea
                            rows={2}
                            value={calNotes}
                            onChange={(e) => {
                              setCalNotesTouched(true);
                              setCalNotes(e.target.value);
                            }}
                            placeholder="Will attend in-person HR Orientation…"
                            className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                          />
                        </div>

                        {/* Required Attendees */}
                        <div>
                          <div className="mb-1.5 flex flex-wrap items-center justify-between gap-1">
                            <span className="text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                              Required Attendees ({calRequired.length})
                            </span>
                            {resolvedSupervisorEmail && (
                              <span className="rounded-full bg-[#327864]/12 px-2 py-0.5 text-[10px] font-semibold text-[#327864]">
                                Supervisor included: {resolvedSupervisorEmail}
                              </span>
                            )}
                          </div>
                          <div className="flex flex-wrap gap-1.5">
                            {calRequired.map((em) => {
                              const label = attendeeLabelMap.get(em.toLowerCase());
                              const isSup =
                                resolvedSupervisorEmail &&
                                em.toLowerCase() === resolvedSupervisorEmail.toLowerCase();
                              return (
                                <span
                                  key={em}
                                  className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-0.5 text-[11px] font-semibold ${
                                    isSup
                                      ? 'border-[#327864] bg-[#327864] text-white'
                                      : 'border-[#327864]/40 bg-white text-[#4C4256]'
                                  }`}
                                  title={em}
                                >
                                  <span>{label ? `${label}` : em}</span>
                                  <button
                                    type="button"
                                    onClick={() => removeRequiredAttendee(em)}
                                    aria-label={`Remove required attendee ${em}`}
                                    className={`ml-0.5 rounded-full p-0.5 transition ${
                                      isSup ? 'hover:bg-white/20' : 'text-gray-400 hover:bg-red-50 hover:text-red-600'
                                    }`}
                                  >
                                    <X className="h-3 w-3" />
                                  </button>
                                </span>
                              );
                            })}
                          </div>
                          <div className="mt-2 flex gap-1.5">
                            <input
                              type="email"
                              value={calNewReqInput}
                              onChange={(e) => setCalNewReqInput(e.target.value)}
                              onKeyDown={(e) => {
                                if (e.key === 'Enter') {
                                  e.preventDefault();
                                  addRequiredAttendee();
                                }
                              }}
                              placeholder="Add required attendee email (e.g. manager@keithteam.com)…"
                              className="flex-1 rounded-lg border border-gray-300 bg-white px-2.5 py-1 text-xs focus:border-[#327864] focus:outline-none"
                            />
                            <button
                              type="button"
                              onClick={addRequiredAttendee}
                              className="inline-flex items-center gap-1 rounded-lg border border-[#327864] bg-white px-2.5 py-1 text-[11px] font-bold text-[#327864] hover:bg-[#327864] hover:text-white"
                            >
                              <Plus className="h-3 w-3" /> Add
                            </button>
                          </div>
                        </div>

                        {/* Optional Attendees (Dynamic AD VPs/EVPs) */}
                        <div className="border-t border-gray-200/80 pt-3">
                          <div className="mb-1.5 flex flex-wrap items-center justify-between gap-1">
                            <span className="text-[11px] font-bold uppercase tracking-wide text-[#536E83]">
                              Optional Attendees ({calOptional.length})
                            </span>
                            <span
                              data-testid="calendar-ad-sync-badge"
                              className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/12 px-2 py-0.5 text-[10px] font-semibold text-[#536E83]"
                            >
                              <Users className="h-3 w-3" />
                              Auto-synced from Active Directory VPs/EVPs
                              {calAdSynced ? ' · Live AD' : ''}
                            </span>
                          </div>
                          <div className="flex flex-wrap gap-1.5">
                            {calOptional.map((em) => {
                              const label = attendeeLabelMap.get(em.toLowerCase());
                              return (
                                <span
                                  key={em}
                                  className="inline-flex items-center gap-1 rounded-full border border-[#536E83]/30 bg-white px-2.5 py-0.5 text-[11px] font-medium text-[#536E83]"
                                  title={em}
                                >
                                  <span>{label ? `${label}` : em}</span>
                                  <button
                                    type="button"
                                    onClick={() => removeOptionalAttendee(em)}
                                    aria-label={`Remove optional attendee ${em}`}
                                    className="ml-0.5 rounded-full p-0.5 text-gray-400 transition hover:bg-red-50 hover:text-red-600"
                                  >
                                    <X className="h-3 w-3" />
                                  </button>
                                </span>
                              );
                            })}
                          </div>
                          <div className="mt-2 flex gap-1.5">
                            <input
                              type="email"
                              value={calNewOptInput}
                              onChange={(e) => setCalNewOptInput(e.target.value)}
                              onKeyDown={(e) => {
                                if (e.key === 'Enter') {
                                  e.preventDefault();
                                  addOptionalAttendee();
                                }
                              }}
                              placeholder="Add optional attendee email…"
                              className="flex-1 rounded-lg border border-gray-300 bg-white px-2.5 py-1 text-xs focus:border-[#536E83] focus:outline-none"
                            />
                            <button
                              type="button"
                              onClick={addOptionalAttendee}
                              className="inline-flex items-center gap-1 rounded-lg border border-[#536E83] bg-white px-2.5 py-1 text-[11px] font-bold text-[#536E83] hover:bg-[#536E83] hover:text-white"
                            >
                              <Plus className="h-3 w-3" /> Add
                            </button>
                          </div>
                        </div>
                      </div>
                    )}
                  </div>

                  {/* Live Staged Provisioning Progress Banner (above Action Bar) */}
                  {part2Progress.state.phase !== 'idle' &&
                    !(liveJob && activeJobId === selectedHandoff.handoffId) && (
                      <div className="border-t border-gray-100 pt-4">
                        <LiveSubmissionProgress
                          state={part2Progress.state}
                          stages={part2Stages}
                          variant="card"
                          isDryRun={effectiveRunMode === 'DryRun'}
                          runningTitle={
                            effectiveRunMode === 'DryRun'
                              ? 'Running Onboarding Dry-Run Simulation…'
                              : 'Dispatching KEITH-DC01 Provisioning Engine…'
                          }
                          completedTitle="Completed"
                          testId="it-part2-live-progress"
                        />
                      </div>
                    )}

                  {/* Full 7-Stage Live KEITH-DC01 Cloud Provisioning Status Panel */}
                  {liveJob && activeJobId === selectedHandoff.handoffId && (
                    <div className="border-t border-gray-100 pt-4">
                      <LiveProvisioningStatusPanel
                        job={liveJob}
                        pollError={liveJobPollError}
                        onRefreshNow={() => void fetchProvisioningJobStatus(selectedHandoff.handoffId)}
                        showBackToQueue
                        onBackToQueue={() => {
                          if (activeJobRecord && liveJob.state === 'Running') {
                            onCompleted(activeJobRecord);
                          } else {
                            onSelectHandoffId(null);
                          }
                        }}
                        onClose={() => {
                          setActiveJobId(null);
                          setLiveJob(null);
                          setActiveJobRecord(null);
                        }}
                      />
                    </div>
                  )}

                  {/* Action Bar */}
                  <div className="flex flex-wrap items-center justify-between gap-3 border-t border-gray-100 pt-4">
                    <div className="text-xs">
                      {banner ? (
                        <span
                          className={`font-semibold ${
                            banner.tone === 'error'
                              ? 'text-red-600'
                              : banner.tone === 'info'
                                ? 'text-[#536E83]'
                                : 'text-[#327864]'
                          }`}
                        >
                          {banner.text}
                        </span>
                      ) : blockers.length > 0 ? (
                        <span className="font-semibold text-amber-700">{blockers[0]}</span>
                      ) : (
                        <span className="font-semibold text-[#327864]">
                          Ready to provision {fullName} ({effectiveEmail})
                        </span>
                      )}
                    </div>

                    <button
                      type="button"
                      disabled={
                        blockers.length > 0 ||
                        submitting ||
                        Boolean(liveJob && activeJobId === selectedHandoff.handoffId && liveJob.state === 'Running')
                      }
                      onClick={() => void handleExecutePart2()}
                      data-testid="it-complete-provision-btn"
                      className={`inline-flex items-center gap-2 rounded-xl px-5 py-2.5 text-sm font-bold text-white shadow-sm disabled:cursor-not-allowed disabled:opacity-50 ${
                        effectiveRunMode === 'DryRun'
                          ? 'bg-amber-600 hover:bg-amber-700'
                          : 'bg-[#327864] hover:bg-[#286352]'
                      }`}
                    >
                      {submitting ||
                      (liveJob && activeJobId === selectedHandoff.handoffId && liveJob.state === 'Running') ? (
                        <>
                          <LoaderCircle className="h-4 w-4 animate-spin" /> Provisioning…
                        </>
                      ) : effectiveRunMode === 'DryRun' ? (
                        <>
                          <FlaskConical className="h-4 w-4" /> Simulate Onboarding (Dry-Run)
                        </>
                      ) : (
                        <>
                          <Play className="h-4 w-4" /> Complete IT Provisioning &amp; Email DQ
                        </>
                      )}
                    </button>
                  </div>
                </div>
              </div>
            </div>

            {/* ======================= RIGHT COLUMN: STICKY LIVE SUMMARY & BRANDED EMAIL PREVIEW ======================= */}
            <aside className="space-y-4 lg:sticky lg:top-[76px] lg:col-span-5 lg:self-start">
              <section
                className="overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-sm"
                data-testid="live-summary-email-preview"
              >
                <div className="flex items-center justify-between gap-2 bg-[#4C4256] px-5 py-3.5 text-white">
                  <div className="flex items-center gap-2">
                    <Mail className="h-4 w-4 text-[#A0DDCF]" />
                    <div>
                      <h3 className="text-sm font-bold">Live Summary &amp; Branded Email Preview</h3>
                      <p className="text-[11px] text-[#A0DDCF]">
                        Zero-HR-Noise Policy: Sent to Dynamic Quest &amp; Internal IT Only
                      </p>
                    </div>
                  </div>
                </div>

                <div className="grid grid-cols-2 gap-2 border-b border-gray-100 bg-[#F8FAFC] p-4 text-xs">
                  {part2Progress.state.phase !== 'idle' && (
                    <div className="col-span-2 mb-1">
                      <LiveSubmissionProgress
                        state={part2Progress.state}
                        stages={part2Stages}
                        variant="compact"
                        isDryRun={effectiveRunMode === 'DryRun'}
                        runningTitle={effectiveRunMode === 'DryRun' ? 'Simulating…' : 'Provisioning…'}
                        completedTitle="Completed"
                        testId="it-rail-live-progress"
                      />
                    </div>
                  )}
                  <div className="rounded-lg border border-gray-200 bg-white px-3 py-2">
                    <span className="block text-[10px] font-semibold uppercase text-gray-400">Assigned Email</span>
                    <span className="font-mono font-bold text-[#327864]">{effectiveEmail || 'Pending'}</span>
                  </div>
                  <div className="rounded-lg border border-gray-200 bg-white px-3 py-2">
                    <span className="block text-[10px] font-semibold uppercase text-gray-400">AD / Entra Target</span>
                    <span className="block truncate font-semibold text-[#4C4256]">
                      {isCloudOnlyUser ? 'Cloud-Only M365 (No AD / No Duo)' : hr.excludeFromKnowBe4 ? 'KB4 Exclusions' : 'Users (Sync)'}
                    </span>
                  </div>
                </div>

                <div className="bg-[#F8FAFC] p-4">
                  <div
                    className="overflow-hidden rounded-xl border border-gray-200 bg-white shadow-inner"
                    dangerouslySetInnerHTML={{ __html: dqEmailHtml }}
                  />
                </div>
              </section>
            </aside>
          </div>
        </div>
      </div>
    );
  }

  /* ==================== QUEUE OVERVIEW MODE (NO PART 2 OPEN) ==================== */
  return (
    <div className="min-h-full bg-[#F8FAFC] px-6 py-6" data-testid="it-onboarding-workspace">
      <div className="mx-auto max-w-[1440px] space-y-5">
        {/* 4-Card Live Operations Pulse Ribbon */}
        <section
          aria-label="Live Operations Pulse"
          data-testid="it-pulse-ribbon"
          className="grid grid-cols-1 gap-4 sm:grid-cols-2 xl:grid-cols-4"
        >
          {/* Card 1: Awaiting IT Setup */}
          <div className="rounded-2xl border border-gray-200 bg-white p-4 shadow-xs">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Awaiting IT Setup
              </span>
              <span
                className={`flex h-8 w-8 items-center justify-center rounded-xl ${
                  pendingHandoffs.length > 0
                    ? 'bg-amber-50 text-amber-600'
                    : 'bg-[#327864]/10 text-[#327864]'
                }`}
              >
                <Clock className="h-4 w-4" />
              </span>
            </div>
            <div className="mt-2 flex flex-wrap items-baseline gap-2">
              <span className="text-2xl font-extrabold text-[#4C4256]">{pendingHandoffs.length}</span>
              <span className="text-xs text-gray-500">
                {pendingHandoffs.length === 1 ? 'pending HR handoff' : 'pending HR handoffs'}
              </span>
              {dryRunPendingCount > 0 && (
                <span className="rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-800 ring-1 ring-amber-300/60">
                  {dryRunPendingCount} Dry-Run
                </span>
              )}
            </div>
            <p className="mt-1 text-[11px] text-gray-500">
              {urgentPendingCount > 0 ? (
                <span className="font-semibold text-[#FC8473]">
                  {urgentPendingCount} starting within 48 hours
                </span>
              ) : (
                'All queued requests within standard lead time'
              )}
            </p>
          </div>

          {/* Card 2: Upcoming 1st Days */}
          <div className="rounded-2xl border border-gray-200 bg-white p-4 shadow-xs">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                Upcoming 1st Days
              </span>
              <span className="flex h-8 w-8 items-center justify-center rounded-xl bg-[#536E83]/12 text-[#536E83]">
                <Calendar className="h-4 w-4" />
              </span>
            </div>
            <div className="mt-2 flex items-baseline gap-2">
              <span className="text-2xl font-extrabold text-[#4C4256]">{upcomingHires.length}</span>
              <span className="text-xs text-gray-500">within next 14 days</span>
            </div>
            <p className="mt-1 text-[11px] text-gray-500">
              Pending &amp; completed live hires (excl. dry-runs)
            </p>
          </div>

          {/* Card 3: M365 License Pool (100% Live — Zero Hardcoded Mock Fallback Numbers) */}
          <div
            data-testid="pulse-license-pool-card"
            title={
              isOptionsLive && lastSyncedInfo
                ? `Last synced from KEITH-DC01: ${lastSyncedInfo.full}`
                : optionsError
                  ? `Sync error: ${optionsError}`
                  : 'Syncing live M365 licenses & Teams numbers'
            }
            className="rounded-2xl border border-gray-200 bg-white p-4 shadow-xs"
          >
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                M365 License Pool
              </span>
              <span className="flex h-8 w-8 items-center justify-center rounded-xl bg-[#327864]/10 text-[#327864]">
                {optionsSyncing && !isOptionsLive ? (
                  <LoaderCircle className="h-4 w-4 animate-spin" />
                ) : (
                  <Layers className="h-4 w-4" />
                )}
              </span>
            </div>

            {!isOptionsLive ? (
              optionsStatus === 'error' ? (
                <div className="mt-2 space-y-1">
                  <div className="flex items-center gap-1.5 text-sm font-bold text-amber-700">
                    <AlertTriangle className="h-4 w-4 shrink-0 text-amber-600" />
                    <span>Sync Unavailable</span>
                  </div>
                  <p className="text-[11px] text-gray-500">
                    {optionsError ? `Live sync failed (${optionsError}).` : 'Could not load /api/onboard-options.'}{' '}
                    {onRefreshOptions && (
                      <button
                        type="button"
                        onClick={() => onRefreshOptions(true)}
                        className="font-semibold text-[#327864] hover:underline"
                      >
                        Retry
                      </button>
                    )}
                  </p>
                </div>
              ) : (
                <div className="mt-2 space-y-1">
                  <div className="flex items-center gap-1.5 text-sm font-bold text-[#536E83]">
                    <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                    <span>Loading…</span>
                  </div>
                  <p className="text-[11px] text-gray-500">Fetching live M365 seats &amp; Teams numbers</p>
                </div>
              )
            ) : (
              <>
                <div className="mt-2 flex flex-wrap items-baseline gap-x-2.5 gap-y-1 text-sm font-bold text-[#4C4256]">
                  <span>
                    Std{' '}
                    <strong
                      className={
                        options.licenses.businessStandard.available <= 0 ? 'text-[#FC8473]' : 'text-[#327864]'
                      }
                    >
                      {options.licenses.businessStandard.available}
                    </strong>
                  </span>
                  <span className="text-gray-300">·</span>
                  <span>
                    Phone{' '}
                    <strong
                      className={options.licenses.teamsPhone.available <= 0 ? 'text-[#FC8473]' : 'text-[#327864]'}
                    >
                      {options.licenses.teamsPhone.available}
                    </strong>
                  </span>
                  <span className="text-gray-300">·</span>
                  <span>
                    Basic{' '}
                    <strong
                      className={options.licenses.businessBasic.available <= 0 ? 'text-[#FC8473]' : 'text-[#327864]'}
                    >
                      {options.licenses.businessBasic.available}
                    </strong>
                  </span>
                </div>
                <p className="mt-1.5 text-[11px] text-gray-500">
                  Available seats · <strong>{options.phones.unassigned.length}</strong> unassigned Teams{' '}
                  {options.phones.unassigned.length === 1 ? 'number' : 'numbers'}
                  {lastSyncedInfo && (
                    <span className="mt-0.5 block text-[10px] text-gray-400" title={lastSyncedInfo.full}>
                      Last synced: {lastSyncedInfo.short}
                    </span>
                  )}
                </p>
              </>
            )}
          </div>

          {/* Card 4: No-MFA PC Staging (Clickable — 100% Live) */}
          <button
            type="button"
            onClick={onNavigateNoMfa}
            data-testid="pulse-no-mfa-card"
            className="group rounded-2xl border border-gray-200 bg-white p-4 text-left shadow-xs transition hover:border-[#327864]/50 hover:shadow-sm"
          >
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-bold uppercase tracking-wider text-gray-500">
                No-MFA PC Staging
              </span>
              <span className="flex h-8 w-8 items-center justify-center rounded-xl bg-[#327864]/10 text-[#327864] transition group-hover:bg-[#327864] group-hover:text-white">
                <ShieldCheck className="h-4 w-4" />
              </span>
            </div>
            {!isOptionsLive ? (
              <div className="mt-2 flex items-center gap-1.5 text-sm font-bold text-[#536E83]">
                {optionsStatus === 'error' ? (
                  <>
                    <AlertTriangle className="h-4 w-4 text-amber-600" />
                    <span className="text-amber-700">Sync Unavailable</span>
                  </>
                ) : (
                  <>
                    <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                    <span>Loading…</span>
                  </>
                )}
              </div>
            ) : (
              <div className="mt-2 flex items-baseline gap-2">
                <span className="text-2xl font-extrabold text-[#4C4256]">{filteredStagingUsers.length}</span>
                <span className="text-xs text-gray-500">
                  {filteredStagingUsers.length === 1 ? 'user in No MFA' : 'users in No MFA'}
                </span>
              </div>
            )}
            <p className="mt-1 inline-flex items-center gap-1 text-[11px] font-semibold text-[#327864] group-hover:underline">
              Open PC Staging Workspace <ArrowRight className="h-3 w-3" />
            </p>
          </button>
        </section>

        {/* Live Provisioning Status Panel (persists after completion or when inspecting an in-flight job) */}
        {liveJob && activeJobId && (
          <LiveProvisioningStatusPanel
            job={liveJob}
            pollError={liveJobPollError}
            onRefreshNow={() => void fetchProvisioningJobStatus(activeJobId)}
            onClose={() => {
              setActiveJobId(null);
              setLiveJob(null);
              setActiveJobRecord(null);
            }}
          />
        )}

        {/* Active Cloud Provisioning & License Watchers (In Progress / WaitingForLicense) */}
        {inFlightProvisioningRecords.length > 0 && (
          <section
            data-testid="active-provisioning-queue"
            className="overflow-hidden rounded-2xl border border-[#536E83]/30 bg-white shadow-sm"
          >
            <div className="flex flex-wrap items-center justify-between gap-3 border-b border-gray-100 bg-[#536E83]/5 px-6 py-3.5">
              <div>
                <h2 className="text-sm font-bold text-[#4C4256]">
                  Active Cloud Provisioning &amp; License Watchers ({inFlightProvisioningRecords.length})
                </h2>
                <p className="text-xs text-gray-500">
                  Live KEITH-DC01 provisioning jobs currently running or waiting for Dynamic Quest M365 license seats.
                </p>
              </div>
            </div>
            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs">
                <thead className="border-b border-gray-200 bg-[#536E83] text-[11px] font-bold uppercase tracking-wide text-white">
                  <tr>
                    <th className="px-5 py-2.5">Employee &amp; Status</th>
                    <th className="px-5 py-2.5">KEITH Email</th>
                    <th className="px-5 py-2.5">Department &amp; Office</th>
                    <th className="px-5 py-2.5">Start Date</th>
                    <th className="px-5 py-2.5 text-right">Live Status</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-100">
                  {inFlightProvisioningRecords.map((rec) => {
                    const isWaitingLicense =
                      rec.status === 'WaitingForLicense' || rec.provisioningStatus === 'WaitingForLicense';
                    const isActiveViewing = activeJobId === rec.handoffId;
                    return (
                      <tr key={rec.handoffId} className="hover:bg-[#F8FAFC]">
                        <td className="px-5 py-3">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <span className="text-sm font-bold text-[#4C4256]">{rec.employeeName}</span>
                            {isWaitingLicense ? (
                              <span
                                data-testid={`queue-waiting-license-badge-${rec.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-0.5 text-[10px] font-bold text-amber-900 ring-1 ring-amber-300/70"
                              >
                                <Clock className="h-3 w-3 text-amber-700" /> WaitingForLicense
                              </span>
                            ) : (
                              <span
                                data-testid={`queue-in-progress-badge-${rec.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2.5 py-0.5 text-[10px] font-bold text-[#536E83] ring-1 ring-[#536E83]/30"
                              >
                                <LoaderCircle className="h-3 w-3 animate-spin" /> In Progress
                              </span>
                            )}
                          </div>
                          <p className="mt-0.5 text-[11px] text-gray-500">{rec.title || 'New Hire'}</p>
                        </td>
                        <td className="px-5 py-3 font-mono font-bold text-[#327864]">
                          {rec.assignedEmail || rec.proposedEmail}
                        </td>
                        <td className="px-5 py-3">
                          <p className="font-semibold text-[#1f1b24]">{rec.department}</p>
                          <p className="text-[11px] text-gray-500">{rec.location}</p>
                        </td>
                        <td className="px-5 py-3 font-semibold text-[#1f1b24]">{rec.startDate || 'TBD'}</td>
                        <td className="whitespace-nowrap px-5 py-3 text-right">
                          <button
                            type="button"
                            onClick={() => {
                              notifiedTerminalJobRef.current = null;
                              setActiveJobRecord(rec);
                              setActiveJobId(rec.handoffId);
                              if (!liveJob || liveJob.handoffId !== rec.handoffId) {
                                setLiveJob({
                                  handoffId: rec.handoffId,
                                  employeeName: rec.employeeName,
                                  assignedEmail: rec.assignedEmail || rec.proposedEmail,
                                  state: isWaitingLicense ? 'WaitingForLicense' : 'Running',
                                  currentStage: isWaitingLicense
                                    ? 'Waiting for M365 license purchase (checking every 5m)…'
                                    : 'Loading live KEITH-DC01 provisioning status…',
                                  steps: DEFAULT_PROVISIONING_STEPS,
                                  log: rec.executionLog ?? [],
                                });
                              }
                            }}
                            className={`inline-flex items-center gap-1.5 rounded-lg px-3 py-1.5 text-xs font-bold transition ${
                              isActiveViewing
                                ? 'bg-[#4C4256] text-white'
                                : 'border border-[#327864]/40 bg-white text-[#327864] hover:bg-[#327864] hover:text-white'
                            }`}
                          >
                            <Zap className="h-3.5 w-3.5" />
                            {isActiveViewing ? 'Viewing Live Progress' : 'View Live Progress'}
                          </button>
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            </div>
          </section>
        )}

        {/* Pending HR Handoffs Queue */}
        <section className="overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-sm">
          <div className="flex flex-wrap items-center justify-between gap-3 border-b border-gray-100 px-6 py-4">
            <div>
              <h2 className="text-base font-bold text-[#4C4256]">
                Pending HR Handoffs Queue ({pendingHandoffs.length})
              </h2>
              <p className="text-xs text-gray-500">
                All new hires originate from HR&apos;s New Hire Request (Part 1). Open a handoff below to complete Part 2 provisioning.
              </p>
            </div>
            <button
              type="button"
              onClick={onNavigateNewHire}
              className="inline-flex items-center gap-1.5 rounded-lg border border-[#327864]/35 bg-[#327864]/8 px-3.5 py-2 text-xs font-bold text-[#327864] transition hover:bg-[#327864] hover:text-white"
            >
              <UserPlus className="h-3.5 w-3.5" /> + New Hire Request
            </button>
          </div>

          {pendingHandoffs.length === 0 ? (
            <div className="px-6 py-14 text-center" data-testid="it-queue-empty-state">
              <div className="mx-auto flex h-14 w-14 items-center justify-center rounded-2xl bg-[#327864]/10 text-[#327864]">
                <UserCheck className="h-7 w-7" />
              </div>
              <h3 className="mt-4 text-base font-bold text-[#4C4256]">No Pending HR Handoffs</h3>
              <p className="mx-auto mt-1 max-w-md text-xs text-gray-500">
                Every submitted new hire request has been completed. Need to initiate an onboarding request directly? Start from the New Hire Request wizard so it enters the standard Part 1 → Part 2 workflow.
              </p>
              <button
                type="button"
                onClick={onNavigateNewHire}
                data-testid="empty-create-new-hire-btn"
                className="mt-5 inline-flex items-center gap-2 rounded-xl bg-[#327864] px-5 py-2.5 text-sm font-bold text-white shadow-sm transition hover:bg-[#286352]"
              >
                <UserPlus className="h-4 w-4" /> + Create New Hire Request
              </button>
            </div>
          ) : (
            <div className="overflow-x-auto">
              <table className="w-full text-left text-xs">
                <thead className="border-b border-gray-200 bg-[#4C4256] text-[11px] font-bold uppercase tracking-wide text-white">
                  <tr>
                    <th className="px-5 py-3">Employee Name &amp; Title</th>
                    <th className="px-5 py-3">Reserved Email</th>
                    <th className="px-5 py-3">Type &amp; Orientation</th>
                    <th className="px-5 py-3">Department &amp; Office</th>
                    <th className="px-5 py-3">Start Date</th>
                    <th className="px-5 py-3">Submitted By</th>
                    <th className="px-5 py-3 text-right">Action</th>
                  </tr>
                </thead>
                <tbody className="divide-y divide-gray-100">
                  {pendingHandoffs.map((item) => {
                    const urgent = isStartingWithin48Hours(item.startDate || '');
                    const reservedEmail = item.assignedEmail || item.proposedEmail || '';
                    const empType = item.employmentType || item.hrData?.employmentType || 'Full-Time';
                    const orientMode = item.orientationMode || item.hrData?.orientationMode || 'In-Person';
                    const transNote = item.transitionNotes || item.hrData?.transitionNotes || '';
                    const itemMobileGear = getRequestedMobileEquipment(item.hrData);
                    const itemPersonalApps = isPersonalPhoneAppsRequested(item.hrData, item.installMobileApps);
                    const isDeleting = deletingId === item.handoffId;

                    return (
                      <tr
                        key={item.handoffId}
                        className={`transition ${
                          item.isDryRun ? 'bg-amber-50/40 hover:bg-amber-50/80' : 'hover:bg-[#F8FAFC]'
                        }`}
                      >
                        <td className="px-5 py-3.5">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <span className="text-sm font-bold text-[#4C4256]">{item.employeeName}</span>
                            {item.isDryRun && (
                              <span
                                data-testid={`queue-dryrun-badge-${item.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-full bg-amber-500 px-2 py-0.5 text-[10px] font-extrabold uppercase tracking-wide text-white"
                              >
                                <FlaskConical className="h-2.5 w-2.5" /> [DRY-RUN]
                              </span>
                            )}
                            {(item.status === 'WaitingForLicense' ||
                              item.provisioningStatus === 'WaitingForLicense') && (
                              <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-900 ring-1 ring-amber-300/70">
                                <Clock className="h-2.5 w-2.5 text-amber-700" /> WaitingForLicense
                              </span>
                            )}
                            {(item.status === 'In Progress' || item.provisioningStatus === 'Running') && (
                              <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2 py-0.5 text-[10px] font-bold text-[#536E83] ring-1 ring-[#536E83]/30">
                                <LoaderCircle className="h-2.5 w-2.5 animate-spin" /> In Progress
                              </span>
                            )}
                            {urgent && (
                              <span className="rounded-full bg-[#FC8473] px-2 py-0.5 text-[10px] font-bold text-white">
                                Urgent Start (&le;48h)
                              </span>
                            )}
                          </div>
                          <p className="mt-0.5 text-xs text-gray-500">{item.title || 'New Hire'}</p>
                          {(itemMobileGear.length > 0 || itemPersonalApps) && (
                            <div className="mt-1.5 flex flex-wrap items-center gap-1">
                              {itemMobileGear.length > 0 && (
                                <span
                                  data-testid={`queue-mobile-badge-${item.handoffId}`}
                                  className="inline-flex items-center gap-1 rounded-full bg-indigo-100 px-2 py-0.5 text-[10px] font-bold text-indigo-800 ring-1 ring-indigo-300/60"
                                >
                                  <Smartphone className="h-2.5 w-2.5" />
                                  Mobile: {itemMobileGear.join(', ')}
                                </span>
                              )}
                              {itemPersonalApps && (
                                <span
                                  data-testid={`queue-personal-apps-badge-${item.handoffId}`}
                                  className="inline-flex items-center gap-1 rounded-full bg-teal-100 px-2 py-0.5 text-[10px] font-bold text-teal-900 ring-1 ring-teal-300/60"
                                >
                                  Personal Apps: Outlook · Teams · Deltek
                                </span>
                              )}
                            </div>
                          )}
                        </td>
                        <td className="px-5 py-3.5">
                          {reservedEmail ? (
                            <div>
                              <span className="font-mono font-bold text-[#327864]">{reservedEmail}</span>
                              <span className="ml-1.5 rounded bg-[#A0DDCF]/40 px-1.5 py-0.5 text-[10px] font-semibold text-[#1f1b24]">
                                Reserved
                              </span>
                            </div>
                          ) : (
                            <span className="italic text-[#536E83]">Computed in Part 2</span>
                          )}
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
                            <p className="mt-1 max-w-[220px] truncate text-[11px] text-gray-500" title={transNote}>
                              {transNote}
                            </p>
                          )}
                        </td>
                        <td className="px-5 py-3.5">
                          <p className="font-semibold text-[#1f1b24]">{item.department}</p>
                          <p className="text-[11px] text-gray-500">{item.location}</p>
                        </td>
                        <td className="px-5 py-3.5 font-semibold text-[#1f1b24]">
                          <div className="flex flex-wrap items-center gap-1.5">
                            <span>{item.startDate || 'TBD'}</span>
                            {(item.previousStartDate || (item.startDateHistory && item.startDateHistory.length > 0)) && (
                              <span
                                data-testid={`queue-rescheduled-badge-${item.handoffId}`}
                                className="rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold text-amber-900 ring-1 ring-amber-300/60"
                              >
                                Rescheduled
                              </span>
                            )}
                          </div>
                          {item.previousStartDate && (
                            <p className="mt-0.5 text-[10.5px] font-normal text-gray-500">
                              Was {item.previousStartDate}
                            </p>
                          )}
                        </td>
                        <td className="px-5 py-3.5 text-gray-600">{item.submittedByName}</td>
                        <td className="whitespace-nowrap px-5 py-3.5 text-right">
                          <div className="inline-flex items-center gap-1.5">
                            {onRescheduleStartDate && (
                              <button
                                type="button"
                                onClick={() => onRescheduleStartDate(item)}
                                data-testid={`queue-reschedule-${item.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-lg border border-[#536E83]/40 bg-white px-2.5 py-2 text-xs font-semibold text-[#536E83] transition hover:bg-[#536E83]/8"
                              >
                                <CalendarClock className="h-3.5 w-3.5" /> Change Start Date
                              </button>
                            )}
                            {item.isDryRun && onDeleteDryRun && (
                              <button
                                type="button"
                                disabled={isDeleting}
                                onClick={() => void handleQueueDeleteDryRun(item.handoffId)}
                                data-testid={`delete-dryrun-${item.handoffId}`}
                                className="inline-flex items-center gap-1 rounded-lg border border-red-200 bg-white px-2.5 py-2 text-xs font-bold text-red-700 transition hover:bg-red-50 disabled:opacity-60"
                              >
                                {isDeleting ? (
                                  <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                                ) : (
                                  <Trash2 className="h-3.5 w-3.5" />
                                )}
                                Delete Dry-Run
                              </button>
                            )}
                            <button
                              type="button"
                              onClick={() => onSelectHandoffId(item.handoffId)}
                              data-testid={`complete-it-setup-${item.handoffId}`}
                              className={`inline-flex items-center gap-1.5 rounded-lg px-3.5 py-2 text-xs font-bold text-white shadow-xs transition ${
                                item.isDryRun
                                  ? 'bg-amber-600 hover:bg-amber-700'
                                  : 'bg-[#327864] hover:bg-[#286352]'
                              }`}
                            >
                              {item.isDryRun ? (
                                <FlaskConical className="h-3.5 w-3.5" />
                              ) : (
                                <UserCheck className="h-3.5 w-3.5" />
                              )}
                              {item.isDryRun ? 'Test Part 2 (Dry-Run)' : 'Complete IT Setup'}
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
        </section>
      </div>
    </div>
  );
}
