import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  AlertTriangle,
  CheckCircle2,
  ChevronDown,
  ChevronRight,
  Cloud,
  FlaskConical,
  FolderLock,
  HardDrive,
  Info,
  LoaderCircle,
  RefreshCw,
  Search,
  ShieldAlert,
  ShieldCheck,
  UserCheck,
  Users,
} from 'lucide-react';
import type { OffboardRunMode } from './KeithOffboardModal';
import type { PortalUser } from '../types/portal';

export interface DriveDirectoryUser {
  displayName?: string | null;
  name?: string | null;
  email?: string | null;
  mail?: string | null;
  userPrincipalName?: string | null;
  department?: string | null;
  jobTitle?: string | null;
  title?: string | null;
  officeLocation?: string | null;
  location?: string | null;
}

export interface DriveMemberSummary {
  samAccountName: string;
  displayName: string;
  email: string;
  department?: string;
  title?: string;
  enabled: boolean;
}

export interface RestrictedDriveSpec {
  id: string;
  letter: string;
  label: string;
  path: string;
  adGroup: string;
  ntfsRights: string;
  sensitivity: 'standard' | 'corporate' | 'sensitive' | 'restricted';
  approvalRequired: boolean;
  approvalNote?: string;
  legacy?: boolean;
  note?: string;
  memberCount: number;
  members: DriveMemberSummary[];
}

export interface StandardDriveSpec {
  letter: string;
  label: string;
  path: string;
}

interface CatalogResponse {
  ok: boolean;
  refreshedAt?: string;
  restrictedDrives?: RestrictedDriveSpec[];
  standardDrives?: StandardDriveSpec[];
  error?: string;
}

interface UserDriveState {
  ok: boolean;
  foundInAd: boolean;
  isCloudOnly: boolean;
  enabled?: boolean;
  samAccountName?: string;
  displayName?: string;
  email?: string;
  department?: string;
  title?: string;
  assignedGroups: string[];
  elevatedGroups?: string[];
  homeFolderPath?: string;
  error?: string;
}

interface DriveUpdateResponse {
  ok: boolean;
  isDryRun?: boolean;
  noChanges?: boolean;
  verified?: boolean;
  handoffId?: string;
  added?: { letter: string; label: string; adGroup: string }[];
  removed?: { letter: string; label: string; adGroup: string }[];
  assignedGroups?: string[];
  executionLog?: string[];
  error?: string;
}

export interface DriveAccessViewProps {
  usersList: DriveDirectoryUser[];
  currentUser: PortalUser;
  runMode: OffboardRunMode;
  onAuditRecorded?: () => void;
}

function getUserEmail(u: DriveDirectoryUser): string {
  return (u.mail || u.userPrincipalName || u.email || '').trim().toLowerCase();
}

function getUserName(u: DriveDirectoryUser): string {
  return (u.displayName || u.name || getUserEmail(u) || 'Unknown User').trim();
}

export default function DriveAccessView({
  usersList,
  currentUser,
  runMode,
  onAuditRecorded,
}: DriveAccessViewProps) {
  const isDryRun = runMode === 'DryRun';

  const [viewMode, setViewMode] = useState<'by-employee' | 'by-drive'>('by-employee');
  const [catalogLoading, setCatalogLoading] = useState(true);
  const [catalogError, setCatalogError] = useState<string | null>(null);
  const [refreshedAt, setRefreshedAt] = useState<string | null>(null);
  const [restrictedDrives, setRestrictedDrives] = useState<RestrictedDriveSpec[]>([]);
  const [standardDrives, setStandardDrives] = useState<StandardDriveSpec[]>([]);

  const [userSearch, setUserSearch] = useState('');
  const [selectedEmail, setSelectedEmail] = useState<string>('');
  const [userLoading, setUserLoading] = useState(false);
  const [userState, setUserState] = useState<UserDriveState | null>(null);
  const [userError, setUserError] = useState<string | null>(null);

  const [draftGroups, setDraftGroups] = useState<string[]>([]);
  const [showLegacyDrives, setShowLegacyDrives] = useState(false);
  const [approvedBy, setApprovedBy] = useState('');
  const [notes, setNotes] = useState('');

  const [submitting, setSubmitting] = useState(false);
  const [resultBanner, setResultBanner] = useState<{
    tone: 'success' | 'warn' | 'error' | 'info';
    title: string;
    detail: string;
    logs?: string[];
  } | null>(null);

  const [auditDriveSearch, setAuditDriveSearch] = useState('');
  const [expandedDriveIds, setExpandedDriveIds] = useState<Record<string, boolean>>({});

  const authHeaders = useMemo(
    () => ({
      'Content-Type': 'application/json',
      'x-keith-user-email': currentUser.email,
      'x-keith-user-role': currentUser.role,
    }),
    [currentUser.email, currentUser.role],
  );

  const loadCatalog = useCallback(async () => {
    setCatalogLoading(true);
    setCatalogError(null);
    try {
      const res = await fetch('/api/drive-access/catalog', {
        headers: authHeaders,
        cache: 'no-store',
      });
      const data = (await res.json()) as CatalogResponse;
      if (!res.ok || !data.ok) {
        throw new Error(data.error || `HTTP ${res.status}`);
      }
      setRestrictedDrives(data.restrictedDrives ?? []);
      setStandardDrives(data.standardDrives ?? []);
      setRefreshedAt(data.refreshedAt ?? new Date().toISOString());
    } catch (err) {
      setCatalogError(err instanceof Error ? err.message : 'Failed to load AD drive catalog.');
    } finally {
      setCatalogLoading(false);
    }
  }, [authHeaders]);

  useEffect(() => {
    void loadCatalog();
  }, [loadCatalog]);

  const sortedUsers = useMemo(() => {
    const seen = new Set<string>();
    const out: DriveDirectoryUser[] = [];
    for (const u of usersList) {
      const em = getUserEmail(u);
      if (!em || seen.has(em)) continue;
      seen.add(em);
      out.push(u);
    }
    return out.sort((a, b) => getUserName(a).localeCompare(getUserName(b)));
  }, [usersList]);

  const filteredUsers = useMemo(() => {
    const q = userSearch.trim().toLowerCase();
    if (!q) return sortedUsers;
    return sortedUsers.filter((u) => {
      const name = getUserName(u).toLowerCase();
      const email = getUserEmail(u);
      const dept = (u.department || '').toLowerCase();
      const title = (u.jobTitle || u.title || '').toLowerCase();
      return name.includes(q) || email.includes(q) || dept.includes(q) || title.includes(q);
    });
  }, [sortedUsers, userSearch]);

  const selectedDirectoryUser = useMemo(
    () => sortedUsers.find((u) => getUserEmail(u) === selectedEmail) ?? null,
    [sortedUsers, selectedEmail],
  );

  const loadUserDrives = useCallback(
    async (email: string) => {
      if (!email) return;
      setUserLoading(true);
      setUserError(null);
      setResultBanner(null);
      try {
        const alias = email.split('@')[0] || '';
        const qs = new URLSearchParams({ email, alias }).toString();
        const res = await fetch(`/api/drive-access/user?${qs}`, {
          headers: authHeaders,
          cache: 'no-store',
        });
        const data = (await res.json()) as UserDriveState;
        if (!res.ok || !data.ok) {
          throw new Error(data.error || `HTTP ${res.status}`);
        }
        setUserState(data);
        setDraftGroups(data.assignedGroups ?? []);
        setApprovedBy('');
        setNotes('');
      } catch (err) {
        setUserState(null);
        setDraftGroups([]);
        setUserError(err instanceof Error ? err.message : 'Failed to inspect AD group memberships.');
      } finally {
        setUserLoading(false);
      }
    },
    [authHeaders],
  );

  const handleSelectEmployee = (email: string) => {
    setSelectedEmail(email);
    setViewMode('by-employee');
    void loadUserDrives(email);
  };

  const activeDrives = useMemo(
    () => restrictedDrives.filter((d) => !d.legacy),
    [restrictedDrives],
  );

  const legacyDrives = useMemo(
    () => restrictedDrives.filter((d) => Boolean(d.legacy)),
    [restrictedDrives],
  );

  const currentAssignedSet = useMemo(
    () => new Set((userState?.assignedGroups ?? []).map((g) => g.toLowerCase())),
    [userState?.assignedGroups],
  );

  const draftSet = useMemo(
    () => new Set(draftGroups.map((g) => g.toLowerCase())),
    [draftGroups],
  );

  const pendingAdds = useMemo(
    () =>
      restrictedDrives.filter(
        (d) =>
          draftSet.has(d.adGroup.toLowerCase()) &&
          !currentAssignedSet.has(d.adGroup.toLowerCase()),
      ),
    [restrictedDrives, draftSet, currentAssignedSet],
  );

  const pendingRemoves = useMemo(
    () =>
      restrictedDrives.filter(
        (d) =>
          !draftSet.has(d.adGroup.toLowerCase()) &&
          currentAssignedSet.has(d.adGroup.toLowerCase()),
      ),
    [restrictedDrives, draftSet, currentAssignedSet],
  );

  const sensitiveAdds = useMemo(
    () => pendingAdds.filter((d) => d.approvalRequired),
    [pendingAdds],
  );

  const hasExecAdd = useMemo(
    () => sensitiveAdds.some((d) => d.letter === 'V:'),
    [sensitiveAdds],
  );

  const hasPendingChanges = pendingAdds.length > 0 || pendingRemoves.length > 0;
  const needsApproval = sensitiveAdds.length > 0;
  const approvalMissing = needsApproval && approvedBy.trim().length < 2;

  const toggleDrive = (adGroup: string) => {
    if (!userState?.foundInAd || userState.enabled === false) return;
    setDraftGroups((prev) => {
      const exists = prev.some((g) => g.toLowerCase() === adGroup.toLowerCase());
      if (exists) {
        return prev.filter((g) => g.toLowerCase() !== adGroup.toLowerCase());
      }
      return [...prev, adGroup];
    });
  };

  const handleResetDraft = () => {
    setDraftGroups(userState?.assignedGroups ?? []);
    setApprovedBy('');
    setNotes('');
    setResultBanner(null);
  };

  const handleApplyChanges = async () => {
    if (!selectedEmail || !userState?.foundInAd || !hasPendingChanges || approvalMissing) return;
    setSubmitting(true);
    setResultBanner(null);
    try {
      const res = await fetch('/api/drive-access/update', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({
          email: selectedEmail,
          alias: userState.samAccountName || selectedEmail.split('@')[0],
          employeeName:
            userState.displayName ||
            (selectedDirectoryUser ? getUserName(selectedDirectoryUser) : selectedEmail),
          department: userState.department || selectedDirectoryUser?.department || '',
          title: userState.title || selectedDirectoryUser?.jobTitle || selectedDirectoryUser?.title || '',
          location: selectedDirectoryUser?.officeLocation || selectedDirectoryUser?.location || '',
          targetGroups: draftGroups,
          approvedBy: approvedBy.trim(),
          notes: notes.trim(),
          isDryRun,
        }),
      });
      const data = (await res.json()) as DriveUpdateResponse;
      if (!res.ok || !data.ok) {
        throw new Error(data.error || `HTTP ${res.status}`);
      }

      if (data.noChanges) {
        setResultBanner({
          tone: 'info',
          title: 'No Active Directory changes required',
          detail: 'The selected drives already match live AD group memberships.',
        });
      } else if (data.isDryRun) {
        setResultBanner({
          tone: 'warn',
          title: 'Dry-Run Simulation Complete (Zero AD Changes Made)',
          detail: `Simulated +${data.added?.length ?? 0} added / -${data.removed?.length ?? 0} removed. Switch the top bar to Live Webhook to commit to Active Directory.`,
          logs: data.executionLog,
        });
        onAuditRecorded?.();
      } else {
        setResultBanner({
          tone: data.verified ? 'success' : 'warn',
          title: data.verified
            ? 'Active Directory Drive Access Updated & Verified'
            : 'AD Update Executed — Verification Warning',
          detail: `Applied +${data.added?.length ?? 0} added / -${data.removed?.length ?? 0} removed directly on KEITH-DC01. The employee will see new mapped drives after signing out and back in (or reconnecting VPN + gpupdate /force).`,
          logs: data.executionLog,
        });
        if (data.assignedGroups) {
          setUserState((prev) =>
            prev ? { ...prev, assignedGroups: data.assignedGroups ?? prev.assignedGroups } : prev,
          );
          setDraftGroups(data.assignedGroups);
        }
        setApprovedBy('');
        setNotes('');
        void loadCatalog();
        onAuditRecorded?.();
      }
    } catch (err) {
      setResultBanner({
        tone: 'error',
        title: 'Drive Access Update Failed',
        detail: err instanceof Error ? err.message : 'Unknown error updating AD groups.',
      });
    } finally {
      setSubmitting(false);
    }
  };

  const renderDriveCard = (drv: RestrictedDriveSpec) => {
    const isChecked = draftSet.has(drv.adGroup.toLowerCase());
    const wasOriginallyAssigned = currentAssignedSet.has(drv.adGroup.toLowerCase());
    const isAdded = isChecked && !wasOriginallyAssigned;
    const isRemoved = !isChecked && wasOriginallyAssigned;
    const isDisabled = !userState?.foundInAd || userState.enabled === false || submitting;

    const borderClass = isAdded
      ? 'border-[#327864] bg-[#327864]/5 ring-1 ring-[#327864]/30'
      : isRemoved
        ? 'border-[#FC8473] bg-[#FC8473]/5 ring-1 ring-[#FC8473]/30'
        : isChecked
          ? 'border-[#327864]/50 bg-white'
          : 'border-slate-200 bg-white hover:border-slate-300';

    return (
      <button
        key={drv.id}
        type="button"
        disabled={isDisabled}
        onClick={() => toggleDrive(drv.adGroup)}
        className={`group flex w-full flex-col rounded-xl border p-4 text-left transition ${borderClass} ${
          isDisabled ? 'cursor-not-allowed opacity-60' : 'cursor-pointer'
        }`}
      >
        <div className="flex items-start justify-between gap-3">
          <div className="flex items-center gap-3">
            <div
              className={`flex h-10 w-10 shrink-0 items-center justify-center rounded-lg text-sm font-bold ${
                isChecked
                  ? 'bg-[#327864] text-white'
                  : 'bg-slate-100 text-[#4C4256] group-hover:bg-slate-200'
              }`}
            >
              {drv.letter}
            </div>
            <div>
              <div className="flex flex-wrap items-center gap-1.5">
                <span className="text-sm font-semibold text-slate-900">{drv.label}</span>
                {drv.sensitivity === 'restricted' && (
                  <span className="rounded-full bg-[#FC8473]/20 px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide text-[#9A2E20]">
                    Restricted
                  </span>
                )}
                {drv.sensitivity === 'sensitive' && (
                  <span className="rounded-full bg-amber-100 px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide text-amber-800">
                    Approval Req.
                  </span>
                )}
                {drv.legacy && (
                  <span className="rounded-full bg-slate-200 px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-slate-600">
                    Legacy
                  </span>
                )}
              </div>
              <div className="mt-0.5 font-mono text-[11px] text-slate-500">{drv.path}</div>
            </div>
          </div>

          <div className="flex flex-col items-end gap-1">
            <div
              className={`flex h-5 w-5 items-center justify-center rounded border text-xs font-bold ${
                isChecked
                  ? 'border-[#327864] bg-[#327864] text-white'
                  : 'border-slate-300 bg-white text-transparent'
              }`}
            >
              ✓
            </div>
            {isAdded && (
              <span className="rounded bg-[#327864] px-1.5 py-0.5 text-[10px] font-bold text-white">
                + ADD
              </span>
            )}
            {isRemoved && (
              <span className="rounded bg-[#FC8473] px-1.5 py-0.5 text-[10px] font-bold text-white">
                − REMOVE
              </span>
            )}
          </div>
        </div>

        <div className="mt-3 flex flex-wrap items-center justify-between gap-2 border-t border-slate-100 pt-2.5 text-[11px] text-slate-500">
          <span className="truncate font-medium text-[#4C4256]" title={drv.adGroup}>
            AD: {drv.adGroup}
          </span>
          <span className="shrink-0 rounded-full bg-slate-100 px-2 py-0.5 font-semibold text-slate-600">
            {drv.memberCount} {drv.memberCount === 1 ? 'member' : 'members'} · {drv.ntfsRights}
          </span>
        </div>

        {drv.approvalNote && (
          <div className="mt-2 flex items-start gap-1.5 rounded-md bg-amber-50 px-2.5 py-1.5 text-[11px] text-amber-900">
            <ShieldAlert className="mt-0.5 h-3.5 w-3.5 shrink-0 text-amber-700" />
            <span>{drv.approvalNote}</span>
          </div>
        )}
        {drv.note && (
          <div className="mt-2 flex items-start gap-1.5 rounded-md bg-slate-50 px-2.5 py-1.5 text-[11px] text-slate-600">
            <Info className="mt-0.5 h-3.5 w-3.5 shrink-0 text-slate-500" />
            <span>{drv.note}</span>
          </div>
        )}
      </button>
    );
  };

  return (
    <div className="mx-auto max-w-[1440px] space-y-5 px-6 py-6">
      <div className="flex flex-wrap items-center justify-between gap-4 rounded-2xl border border-slate-200 bg-white px-6 py-5 shadow-sm">
        <div className="flex items-start gap-3.5">
          <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-[#327864]/10 text-[#327864]">
            <HardDrive className="h-6 w-6" />
          </div>
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <h2 className="text-lg font-bold text-[#4C4256]">Network Drive Access Manager</h2>
              <span className="rounded-full bg-[#327864]/10 px-2.5 py-0.5 text-[11px] font-bold uppercase tracking-wider text-[#327864]">
                IT Only · Native AD
              </span>
              {isDryRun && (
                <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2.5 py-0.5 text-[11px] font-bold text-amber-800">
                  <FlaskConical className="h-3 w-3" /> Dry-Run Simulation
                </span>
              )}
            </div>
            <p className="mt-1 text-xs text-slate-500">
              Directly manages <code className="font-semibold text-slate-700">KEITH-FS01</code> GPO & NTFS Security Groups on{' '}
              <code className="font-semibold text-slate-700">KEITH-DC01</code> without Dynamic Quest tickets.
              {refreshedAt && (
                <span className="ml-2 text-slate-400">
                  · Catalog synced {new Date(refreshedAt).toLocaleTimeString()}
                </span>
              )}
            </p>
          </div>
        </div>

        <div className="flex items-center gap-2">
          <div className="inline-flex rounded-lg border border-slate-200 bg-slate-50 p-1">
            <button
              type="button"
              onClick={() => setViewMode('by-employee')}
              className={`inline-flex items-center gap-1.5 rounded-md px-3 py-1.5 text-xs font-semibold transition ${
                viewMode === 'by-employee'
                  ? 'bg-[#327864] text-white shadow-sm'
                  : 'text-slate-600 hover:text-slate-900'
              }`}
            >
              <UserCheck className="h-3.5 w-3.5" /> Assign by Employee
            </button>
            <button
              type="button"
              onClick={() => setViewMode('by-drive')}
              className={`inline-flex items-center gap-1.5 rounded-md px-3 py-1.5 text-xs font-semibold transition ${
                viewMode === 'by-drive'
                  ? 'bg-[#4C4256] text-white shadow-sm'
                  : 'text-slate-600 hover:text-slate-900'
              }`}
            >
              <FolderLock className="h-3.5 w-3.5" /> Audit by Drive
            </button>
          </div>

          <button
            type="button"
            onClick={() => {
              void loadCatalog();
              if (selectedEmail) void loadUserDrives(selectedEmail);
            }}
            disabled={catalogLoading}
            className="inline-flex items-center gap-1.5 rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs font-semibold text-slate-700 hover:bg-slate-50 disabled:opacity-50"
          >
            <RefreshCw className={`h-3.5 w-3.5 ${catalogLoading ? 'animate-spin' : ''}`} />
            Refresh AD
          </button>
        </div>
      </div>

      {catalogError && (
        <div className="flex items-start gap-2.5 rounded-xl border border-[#FC8473]/50 bg-[#FC8473]/10 px-4 py-3 text-xs text-[#8C2B1D]">
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" />
          <div>
            <strong>Could not load AD drive catalog:</strong> {catalogError}
          </div>
        </div>
      )}

      {viewMode === 'by-employee' ? (
        <div className="grid grid-cols-1 gap-5 lg:grid-cols-12">
          <div className="flex flex-col rounded-2xl border border-slate-200 bg-white shadow-sm lg:col-span-4">
            <div className="border-b border-slate-100 p-4">
              <div className="flex items-center justify-between">
                <h3 className="text-sm font-bold text-[#4C4256]">Select Active Employee</h3>
                <span className="rounded-full bg-slate-100 px-2 py-0.5 text-[11px] font-semibold text-slate-600">
                  {filteredUsers.length} / {sortedUsers.length}
                </span>
              </div>
              <div className="relative mt-2.5">
                <Search className="pointer-events-none absolute left-3 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-slate-400" />
                <input
                  type="text"
                  value={userSearch}
                  onChange={(e) => setUserSearch(e.target.value)}
                  placeholder="Search name, email, or department..."
                  className="w-full rounded-lg border border-slate-200 bg-slate-50 py-2 pl-9 pr-3 text-xs text-slate-800 placeholder:text-slate-400 focus:border-[#327864] focus:bg-white focus:outline-none"
                />
              </div>
            </div>

            <div className="max-h-[620px] divide-y divide-slate-100 overflow-y-auto">
              {filteredUsers.map((u) => {
                const email = getUserEmail(u);
                const name = getUserName(u);
                const isSelected = email === selectedEmail;
                return (
                  <button
                    key={email}
                    type="button"
                    onClick={() => handleSelectEmployee(email)}
                    className={`flex w-full items-center justify-between gap-2 px-4 py-3 text-left transition ${
                      isSelected
                        ? 'border-l-4 border-l-[#327864] bg-[#327864]/10'
                        : 'hover:bg-slate-50'
                    }`}
                  >
                    <div className="min-w-0">
                      <div className="truncate text-xs font-semibold text-slate-900">{name}</div>
                      <div className="truncate text-[11px] text-slate-500">{email}</div>
                      {(u.department || u.jobTitle || u.title) && (
                        <div className="mt-0.5 truncate text-[10px] text-slate-400">
                          {[u.jobTitle || u.title, u.department].filter(Boolean).join(' · ')}
                        </div>
                      )}
                    </div>
                    <ChevronRight
                      className={`h-4 w-4 shrink-0 ${
                        isSelected ? 'text-[#327864]' : 'text-slate-300'
                      }`}
                    />
                  </button>
                );
              })}
              {filteredUsers.length === 0 && (
                <div className="px-4 py-8 text-center text-xs text-slate-400">
                  No active employees match “{userSearch}”.
                </div>
              )}
            </div>
          </div>

          <div className="space-y-4 lg:col-span-8">
            {!selectedEmail ? (
              <div className="flex flex-col items-center justify-center rounded-2xl border border-dashed border-slate-300 bg-white px-6 py-16 text-center">
                <HardDrive className="h-10 w-10 text-slate-300" />
                <h3 className="mt-3 text-sm font-bold text-[#4C4256]">
                  Choose an employee to view or assign network drives
                </h3>
                <p className="mt-1 max-w-md text-xs text-slate-500">
                  Queries <code className="font-semibold">KEITH-DC01</code> in real time to check current AD Security Group memberships across all restricted{' '}
                  <code className="font-semibold">KEITH-FS01</code> shares.
                </p>
              </div>
            ) : (
              <>
                <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm">
                  <div className="flex flex-wrap items-start justify-between gap-3">
                    <div>
                      <div className="flex flex-wrap items-center gap-2">
                        <h3 className="text-base font-bold text-slate-900">
                          {userState?.displayName ||
                            (selectedDirectoryUser ? getUserName(selectedDirectoryUser) : selectedEmail)}
                        </h3>
                        {userLoading ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-slate-100 px-2.5 py-0.5 text-[11px] font-semibold text-slate-600">
                            <LoaderCircle className="h-3 w-3 animate-spin" /> Querying KEITH-DC01...
                          </span>
                        ) : userState?.foundInAd ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-[#327864]/10 px-2.5 py-0.5 text-[11px] font-semibold text-[#327864]">
                            <ShieldCheck className="h-3 w-3" /> AD Account: {userState.samAccountName}
                          </span>
                        ) : userState?.isCloudOnly ? (
                          <span className="inline-flex items-center gap-1 rounded-full bg-sky-100 px-2.5 py-0.5 text-[11px] font-semibold text-sky-800">
                            <Cloud className="h-3 w-3" /> Cloud-Only M365 User
                          </span>
                        ) : null}
                        {userState?.foundInAd && userState.enabled === false && (
                          <span className="rounded-full bg-[#FC8473]/20 px-2.5 py-0.5 text-[11px] font-bold text-[#9A2E20]">
                            AD Account Disabled
                          </span>
                        )}
                      </div>
                      <p className="mt-0.5 text-xs text-slate-500">
                        {selectedEmail}
                        {(userState?.title || selectedDirectoryUser?.jobTitle) &&
                          ` · ${userState?.title || selectedDirectoryUser?.jobTitle}`}
                        {(userState?.department || selectedDirectoryUser?.department) &&
                          ` · ${userState?.department || selectedDirectoryUser?.department}`}
                      </p>
                    </div>

                    {userState?.foundInAd && (
                      <div className="text-right">
                        <div className="text-[11px] font-semibold uppercase tracking-wide text-slate-400">
                          Restricted Drives Held
                        </div>
                        <div className="text-lg font-bold text-[#327864]">
                          {userState.assignedGroups.length}
                        </div>
                      </div>
                    )}
                  </div>

                  {userError && (
                    <div className="mt-3 rounded-lg border border-[#FC8473]/50 bg-[#FC8473]/10 px-3 py-2 text-xs text-[#8C2B1D]">
                      {userError}
                    </div>
                  )}

                  {userState?.isCloudOnly && (
                    <div className="mt-3 flex items-start gap-2.5 rounded-xl border border-sky-200 bg-sky-50 px-4 py-3 text-xs text-sky-900">
                      <Cloud className="mt-0.5 h-4 w-4 shrink-0 text-sky-700" />
                      <div>
                        <strong>Cloud-Only M365 Account:</strong> No on-premises Active Directory account was found for{' '}
                        <code>{selectedEmail}</code>. Mapped network drives (<code>\\KEITH-FS01</code>) apply only to hybrid/AD domain accounts.
                      </div>
                    </div>
                  )}

                  {userState?.elevatedGroups && userState.elevatedGroups.length > 0 && (
                    <div className="mt-3 flex items-center gap-2 rounded-lg border border-slate-200 bg-slate-50 px-3 py-2 text-[11px] text-slate-600">
                      <Info className="h-3.5 w-3.5 shrink-0 text-[#536E83]" />
                      <span>
                        Elevated AD membership detected:{' '}
                        <strong className="text-slate-800">{userState.elevatedGroups.join(', ')}</strong> (not modified by this tool).
                      </span>
                    </div>
                  )}
                </div>

                {resultBanner && (
                  <div
                    className={`rounded-xl border px-4 py-3.5 text-xs ${
                      resultBanner.tone === 'success'
                        ? 'border-[#327864]/40 bg-[#327864]/10 text-[#1E4F41]'
                        : resultBanner.tone === 'warn'
                          ? 'border-amber-300 bg-amber-50 text-amber-900'
                          : resultBanner.tone === 'error'
                            ? 'border-[#FC8473] bg-[#FC8473]/10 text-[#8C2B1D]'
                            : 'border-slate-200 bg-slate-50 text-slate-700'
                    }`}
                  >
                    <div className="flex items-start gap-2.5">
                      {resultBanner.tone === 'success' ? (
                        <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-[#327864]" />
                      ) : (
                        <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" />
                      )}
                      <div className="min-w-0 flex-1">
                        <div className="font-bold">{resultBanner.title}</div>
                        <div className="mt-0.5">{resultBanner.detail}</div>
                        {resultBanner.logs && resultBanner.logs.length > 0 && (
                          <pre className="mt-2 max-h-36 overflow-auto rounded-lg bg-slate-900 p-2.5 font-mono text-[11px] text-slate-100">
                            {resultBanner.logs.join('\n')}
                          </pre>
                        )}
                      </div>
                    </div>
                  </div>
                )}

                <div className="rounded-2xl border border-slate-200 bg-white p-5 shadow-sm">
                  <div className="mb-3 flex items-center justify-between">
                    <div>
                      <h4 className="text-sm font-bold text-[#4C4256]">
                        Group-Controlled Restricted Drives
                      </h4>
                      <p className="text-[11px] text-slate-500">
                        Check or uncheck drives to stage AD Security Group changes for this employee.
                      </p>
                    </div>
                  </div>

                  {catalogLoading && activeDrives.length === 0 ? (
                    <div className="flex items-center justify-center py-10 text-xs text-slate-400">
                      <LoaderCircle className="mr-2 h-4 w-4 animate-spin" /> Loading drives from KEITH-DC01...
                    </div>
                  ) : (
                    <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
                      {activeDrives.map(renderDriveCard)}
                    </div>
                  )}

                  {legacyDrives.length > 0 && (
                    <div className="mt-4 border-t border-slate-100 pt-3">
                      <button
                        type="button"
                        onClick={() => setShowLegacyDrives((v) => !v)}
                        className="inline-flex items-center gap-1.5 text-xs font-semibold text-slate-500 hover:text-slate-800"
                      >
                        {showLegacyDrives ? (
                          <ChevronDown className="h-3.5 w-3.5" />
                        ) : (
                          <ChevronRight className="h-3.5 w-3.5" />
                        )}
                        Legacy / 0-Member Drives ({legacyDrives.length})
                      </button>
                      {showLegacyDrives && (
                        <div className="mt-3 grid grid-cols-1 gap-3 md:grid-cols-2">
                          {legacyDrives.map(renderDriveCard)}
                        </div>
                      )}
                    </div>
                  )}

                  {userState?.foundInAd && (
                    <div className="mt-5 rounded-xl border border-slate-200 bg-slate-50 p-4">
                      <div className="flex flex-wrap items-center justify-between gap-2">
                        <div className="text-xs font-bold text-[#4C4256]">
                          Pending Active Directory Changes
                        </div>
                        {hasPendingChanges && (
                          <button
                            type="button"
                            onClick={handleResetDraft}
                            className="text-xs font-semibold text-slate-500 underline hover:text-slate-800"
                          >
                            Reset Changes
                          </button>
                        )}
                      </div>

                      {!hasPendingChanges ? (
                        <p className="mt-1.5 text-xs text-slate-500">
                          No unsaved changes. Click any drive card above to grant or revoke access.
                        </p>
                      ) : (
                        <div className="mt-3 space-y-3">
                          <div className="flex flex-wrap gap-2 text-xs">
                            {pendingAdds.map((d) => (
                              <span
                                key={`add-${d.id}`}
                                className="inline-flex items-center gap-1 rounded-full bg-[#327864]/15 px-2.5 py-1 font-semibold text-[#1E4F41]"
                              >
                                + Grant {d.letter} {d.label}
                              </span>
                            ))}
                            {pendingRemoves.map((d) => (
                              <span
                                key={`rem-${d.id}`}
                                className="inline-flex items-center gap-1 rounded-full bg-[#FC8473]/20 px-2.5 py-1 font-semibold text-[#9A2E20]"
                              >
                                − Revoke {d.letter} {d.label}
                              </span>
                            ))}
                          </div>

                          <div className="grid grid-cols-1 gap-3 md:grid-cols-2">
                            <div>
                              <label className="block text-[11px] font-bold text-slate-700">
                                Approved By{' '}
                                {needsApproval ? (
                                  <span className="text-[#D94E3B]">
                                    * Required{hasExecAdd ? ' (Alex L or Dodie only for V:)' : ''}
                                  </span>
                                ) : (
                                  <span className="font-normal text-slate-400">(Optional)</span>
                                )}
                              </label>
                              <input
                                type="text"
                                value={approvedBy}
                                onChange={(e) => setApprovedBy(e.target.value)}
                                placeholder={
                                  hasExecAdd
                                    ? 'e.g. Alex Lazowick or Dodie Keith-Lazowick'
                                    : 'e.g. Nicole Connors, Paul Weinberg, Alexis Morales'
                                }
                                className={`mt-1 w-full rounded-lg border bg-white px-3 py-2 text-xs focus:outline-none ${
                                  approvalMissing
                                    ? 'border-[#FC8473] focus:border-[#D94E3B]'
                                    : 'border-slate-200 focus:border-[#327864]'
                                }`}
                              />
                            </div>
                            <div>
                              <label className="block text-[11px] font-bold text-slate-700">
                                Ticket / Reason Notes{' '}
                                <span className="font-normal text-slate-400">(Optional)</span>
                              </label>
                              <input
                                type="text"
                                value={notes}
                                onChange={(e) => setNotes(e.target.value)}
                                placeholder="e.g. Role transfer, project assignment, manager request"
                                className="mt-1 w-full rounded-lg border border-slate-200 bg-white px-3 py-2 text-xs focus:border-[#327864] focus:outline-none"
                              />
                            </div>
                          </div>

                          <div className="flex flex-wrap items-center justify-between gap-3 pt-1">
                            <p className="text-[11px] text-slate-500">
                              Executed by <strong>{currentUser.email}</strong> · Logged to Audit Ledger & CSV.
                            </p>
                            <button
                              type="button"
                              disabled={submitting || approvalMissing}
                              onClick={() => void handleApplyChanges()}
                              className={`inline-flex items-center gap-2 rounded-lg px-4 py-2 text-xs font-bold text-white shadow-sm transition disabled:cursor-not-allowed disabled:opacity-50 ${
                                isDryRun
                                  ? 'bg-amber-600 hover:bg-amber-700'
                                  : 'bg-[#327864] hover:bg-[#276150]'
                              }`}
                            >
                              {submitting ? (
                                <LoaderCircle className="h-4 w-4 animate-spin" />
                              ) : isDryRun ? (
                                <FlaskConical className="h-4 w-4" />
                              ) : (
                                <ShieldCheck className="h-4 w-4" />
                              )}
                              {submitting
                                ? 'Updating Active Directory...'
                                : isDryRun
                                  ? 'Run Dry-Run Preview'
                                  : 'Apply Drive Changes (Live AD)'}
                            </button>
                          </div>
                        </div>
                      )}
                    </div>
                  )}
                </div>

                {standardDrives.length > 0 && (
                  <div className="rounded-2xl border border-slate-200 bg-white px-5 py-4 shadow-sm">
                    <div className="text-xs font-bold text-[#4C4256]">
                      Standard All-User GPO Drives (Auto-Mapped for All Domain Users)
                    </div>
                    <div className="mt-2.5 flex flex-wrap gap-2">
                      {standardDrives.map((sd) => (
                        <span
                          key={sd.letter}
                          title={sd.path}
                          className="inline-flex items-center gap-1.5 rounded-lg border border-slate-200 bg-slate-50 px-2.5 py-1 text-[11px] text-slate-600"
                        >
                          <strong className="text-[#4C4256]">{sd.letter}</strong>
                          <span>{sd.label}</span>
                        </span>
                      ))}
                    </div>
                  </div>
                )}
              </>
            )}
          </div>
        </div>
      ) : (
        <div className="space-y-4">
          <div className="flex flex-wrap items-center justify-between gap-3 rounded-2xl border border-slate-200 bg-white px-5 py-4 shadow-sm">
            <div className="flex items-center gap-2 text-xs text-slate-600">
              <Users className="h-4 w-4 text-[#327864]" />
              <span>
                Click any restricted drive below to inspect live Active Directory members or jump directly to edit a user.
              </span>
            </div>
            <div className="relative w-full sm:w-72">
              <Search className="pointer-events-none absolute left-3 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-slate-400" />
              <input
                type="text"
                value={auditDriveSearch}
                onChange={(e) => setAuditDriveSearch(e.target.value)}
                placeholder="Filter drives or member names..."
                className="w-full rounded-lg border border-slate-200 bg-slate-50 py-1.5 pl-9 pr-3 text-xs focus:border-[#327864] focus:bg-white focus:outline-none"
              />
            </div>
          </div>

          <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
            {restrictedDrives
              .filter((drv) => {
                const q = auditDriveSearch.trim().toLowerCase();
                if (!q) return true;
                return (
                  drv.letter.toLowerCase().includes(q) ||
                  drv.label.toLowerCase().includes(q) ||
                  drv.adGroup.toLowerCase().includes(q) ||
                  drv.members.some(
                    (m) =>
                      m.displayName.toLowerCase().includes(q) ||
                      m.email.toLowerCase().includes(q) ||
                      m.samAccountName.toLowerCase().includes(q),
                  )
                );
              })
              .map((drv) => {
                const isOpen = Boolean(expandedDriveIds[drv.id]) || auditDriveSearch.trim().length > 0;
                return (
                  <div
                    key={drv.id}
                    className="overflow-hidden rounded-2xl border border-slate-200 bg-white shadow-sm"
                  >
                    <button
                      type="button"
                      onClick={() =>
                        setExpandedDriveIds((prev) => ({ ...prev, [drv.id]: !prev[drv.id] }))
                      }
                      className="flex w-full items-center justify-between gap-3 px-5 py-4 text-left hover:bg-slate-50"
                    >
                      <div className="flex items-center gap-3">
                        <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-[#4C4256] text-sm font-bold text-white">
                          {drv.letter}
                        </div>
                        <div>
                          <div className="flex items-center gap-2">
                            <span className="text-sm font-bold text-slate-900">{drv.label}</span>
                            {drv.sensitivity === 'restricted' && (
                              <span className="rounded-full bg-[#FC8473]/20 px-2 py-0.5 text-[10px] font-bold uppercase text-[#9A2E20]">
                                Restricted
                              </span>
                            )}
                          </div>
                          <div className="text-[11px] text-slate-500">
                            {drv.adGroup} · <span className="font-mono">{drv.path}</span>
                          </div>
                        </div>
                      </div>
                      <div className="flex items-center gap-2">
                        <span className="rounded-full bg-[#327864]/10 px-2.5 py-1 text-xs font-bold text-[#327864]">
                          {drv.memberCount}
                        </span>
                        {isOpen ? (
                          <ChevronDown className="h-4 w-4 text-slate-400" />
                        ) : (
                          <ChevronRight className="h-4 w-4 text-slate-400" />
                        )}
                      </div>
                    </button>

                    {isOpen && (
                      <div className="border-t border-slate-100 bg-slate-50/60 px-5 py-3">
                        {drv.members.length === 0 ? (
                          <div className="py-2 text-xs text-slate-400">
                            No members currently assigned to this AD Security Group.
                          </div>
                        ) : (
                          <div className="divide-y divide-slate-200/70">
                            {drv.members.map((m) => (
                              <div
                                key={m.samAccountName}
                                className="flex items-center justify-between gap-2 py-2"
                              >
                                <div className="min-w-0">
                                  <div className="flex items-center gap-2">
                                    <span className="truncate text-xs font-semibold text-slate-800">
                                      {m.displayName}
                                    </span>
                                    {!m.enabled && (
                                      <span className="rounded bg-[#FC8473]/20 px-1.5 py-0.5 text-[10px] font-bold text-[#9A2E20]">
                                        Disabled
                                      </span>
                                    )}
                                  </div>
                                  <div className="truncate text-[11px] text-slate-500">
                                    {m.email || m.samAccountName}
                                    {m.department ? ` · ${m.department}` : ''}
                                  </div>
                                </div>
                                {m.email && (
                                  <button
                                    type="button"
                                    onClick={() => handleSelectEmployee(m.email.toLowerCase())}
                                    className="shrink-0 rounded-md border border-slate-200 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#327864] hover:border-[#327864] hover:bg-[#327864]/5"
                                  >
                                    Manage
                                  </button>
                                )}
                              </div>
                            ))}
                          </div>
                        )}
                      </div>
                    )}
                  </div>
                );
              })}
          </div>
        </div>
      )}
    </div>
  );
}