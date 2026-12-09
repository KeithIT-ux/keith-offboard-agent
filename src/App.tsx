/**
 * App.tsx
 * ---------------------------------------------------------------------------
 * KEITH People & Access Portal
 * Executive left-sidebar command shell with strict role cloaking,
 * slim 56px sticky context bar, Preview-as-HR mode for IT admins,
 * and official KEITH Pantone color tokens:
 *   - Primary Green   (#327864)
 *   - Primary Grey    (#4C4256)
 *   - KEITH Coral     (#FC8473)
 *   - KEITH Blue      (#536E83)
 *   - KEITH Turquoise (#A0DDCF)
 * ---------------------------------------------------------------------------
 */

import { Component, useCallback, useEffect, useMemo, useState, type ErrorInfo, type ReactNode } from 'react';
import {
  Building2,
  ChevronRight,
  Eye,
  EyeOff,
  FlaskConical,
  Lock,
  Radio,
  RefreshCw,
  ShieldAlert,
  ShieldCheck,
  Users,
} from 'lucide-react';
import { PortalAuthProvider, usePortalAuth } from './auth/PortalAuthContext';
import HrNewHireWizard from './components/HrNewHireWizard';
import ItOnboardingWorkspace from './components/ItOnboardingWorkspace';
import KeithOffboardModal, {
  FALLBACK_KEITH_USERS,
  fetchKeithDirectory,
  type EntraUser,
  type OffboardRunMode,
} from './components/KeithOffboardModal';
import {
  EMPTY_ONBOARD_OPTIONS,
  activateNoMfaUser,
  fetchKeithOnboardOptions,
  fetchLiveNoMfaMembers,
  type NoMfaStagingUser,
  type OnboardOptionsResponse,
} from './components/KeithOnboardPanel';
import NoMfaStagingView from './components/NoMfaStagingView';
import DriveAccessView from './components/DriveAccessView';
import LifecycleDatabaseView from './components/LifecycleDatabaseView';
import PortalSidebar from './components/PortalSidebar';
import ProfileChangeWorkspace, { type LifecycleDirectoryUser } from './components/ProfileChangeWorkspace';
import TempLeaveWorkspace from './components/TempLeaveWorkspace';
import RescheduleStartDateModal from './components/RescheduleStartDateModal';
import SubmissionHistoryView from './components/SubmissionHistoryView';
import {
  HR_ALLOWLIST,
  IT_ADMIN_ALLOWLIST,
  PORTAL_PROFILES,
  type PortalRole,
  type PortalSubmissionRecord,
  type PortalTabId,
  type PortalUser,
} from './types/portal';
import { filterNoMfaStagingUsers } from './utils/keithPortalBuilders';

interface PortalErrorBoundaryProps {
  resetKey: string;
  children: ReactNode;
}

interface PortalErrorBoundaryState {
  error: Error | null;
}

class PortalErrorBoundary extends Component<PortalErrorBoundaryProps, PortalErrorBoundaryState> {
  state: PortalErrorBoundaryState = { error: null };

  static getDerivedStateFromError(error: Error): PortalErrorBoundaryState {
    return { error };
  }

  componentDidCatch(error: Error, info: ErrorInfo) {
    console.error('[KEITH Portal Workspace Error]', error, info.componentStack);
  }

  componentDidUpdate(prevProps: PortalErrorBoundaryProps) {
    if (this.state.error && prevProps.resetKey !== this.props.resetKey) {
      this.setState({ error: null });
    }
  }

  render() {
    if (this.state.error) {
      return (
        <div className="mx-auto max-w-2xl px-6 py-12" data-testid="workspace-error-boundary">
          <div className="overflow-hidden rounded-2xl border border-[#FC8473]/50 bg-white shadow-sm">
            <div className="flex items-center gap-3 bg-[#4C4256] px-6 py-4 text-white">
              <div className="flex h-9 w-9 items-center justify-center rounded-xl bg-[#FC8473] text-white">
                <ShieldAlert className="h-5 w-5" />
              </div>
              <div>
                <h2 className="text-base font-bold">Workspace Display Error</h2>
                <p className="text-xs text-[#A0DDCF]">
                  Something unexpected interrupted this view. Your saved data is safe.
                </p>
              </div>
            </div>
            <div className="space-y-4 p-6 text-xs text-[#1f1b24]">
              <div className="rounded-xl border border-red-200 bg-red-50 px-4 py-3 font-mono text-red-800">
                {this.state.error.message || 'Unknown rendering error'}
              </div>
              <div className="flex items-center justify-end gap-2">
                <button
                  type="button"
                  onClick={() => this.setState({ error: null })}
                  className="inline-flex items-center gap-1.5 rounded-lg bg-[#327864] px-4 py-2 text-xs font-bold text-white shadow-xs transition hover:bg-[#286352]"
                >
                  <RefreshCw className="h-3.5 w-3.5" />
                  Reload Workspace
                </button>
              </div>
            </div>
          </div>
        </div>
      );
    }
    return this.props.children;
  }
}

function readInitialDeepLink(): { tab: string | null; handoffId: string | null } {
  if (typeof window === 'undefined') return { tab: null, handoffId: null };
  const params = new URLSearchParams(window.location.search);
  return {
    tab: params.get('tab'),
    handoffId: params.get('handoffId'),
  };
}

function getViewContextMeta(
  tab: PortalTabId,
  hasOpenPart2: boolean,
): { section: string; title: string; subtitle?: string } {
  switch (tab) {
    case 'hr-new-hire':
    case 'hr-form':
      return { section: 'HR WORKSPACE', title: 'New Hire Request' };
    case 'hr-history':
      return { section: 'HR WORKSPACE', title: 'Submitted Hires & Dates' };
    case 'profile-change':
      return { section: 'HR WORKSPACE', title: 'Profile & Status Change' };
    case 'temp-leave':
      return { section: 'HR WORKSPACE', title: 'Temporary Leave' };
    case 'it-queue':
      return hasOpenPart2
        ? { section: 'IT OPERATIONS', title: 'IT Onboarding Queue', subtitle: 'Part 2 Provisioning' }
        : { section: 'IT OPERATIONS', title: 'IT Onboarding Queue' };
    case 'offboard':
      return { section: 'HR WORKSPACE', title: 'Employee Offboarding' };
    case 'no-mfa':
      return { section: 'IT OPERATIONS', title: 'No-MFA PC Staging' };
    case 'drive-access':
      return { section: 'IT OPERATIONS', title: 'Network Drive Access' };
    case 'lifecycle-db':
      return { section: 'IT OPERATIONS', title: 'Lifecycle Database', subtitle: 'Azure SQL · M365 & Non-M365' };
    case 'it-history':
      return { section: 'GOVERNANCE', title: 'Audit Ledger & History' };
  }
}

function SignInScreen() {
  const { msalConfigured, loading, authError, unauthorizedEmail, signInWithMicrosoft, signInWithAllowlistEmail } =
    usePortalAuth();

  const hrProfiles = useMemo(
    () =>
      HR_ALLOWLIST.map((email) => ({
        email,
        displayName: PORTAL_PROFILES[email]?.displayName ?? email,
        title: PORTAL_PROFILES[email]?.title ?? 'Human Resources',
      })),
    [],
  );

  const itProfiles = useMemo(
    () =>
      IT_ADMIN_ALLOWLIST.map((email) => ({
        email,
        displayName: PORTAL_PROFILES[email]?.displayName ?? email,
        title: PORTAL_PROFILES[email]?.title ?? 'IT Admin',
      })),
    [],
  );

  return (
    <div className="flex min-h-screen items-center justify-center bg-[#F8FAFC] p-6">
      <div className="w-full max-w-xl overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-xl">
        <div className="bg-[#4C4256] px-7 py-6 text-white">
          <div className="flex items-center gap-3.5">
            <div className="flex h-11 w-11 items-center justify-center rounded-xl bg-[#327864] shadow-inner">
              <Building2 className="h-6 w-6 text-white" />
            </div>
            <div>
              <h1 className="text-xl font-bold tracking-tight">KEITH People &amp; Access Portal</h1>
              <p className="text-xs font-medium text-[#A0DDCF]">
                Keith &amp; Associates, Inc. · Microsoft 365 Single Sign-On (@keithteam.com)
              </p>
            </div>
          </div>
        </div>
        <div className="h-1 bg-[#327864]" />

        <div className="space-y-5 p-7">
          {unauthorizedEmail && (
            <div className="flex items-start gap-2.5 rounded-xl border-l-4 border-[#FC8473] bg-[#FC8473]/15 px-4 py-3 text-xs text-[#7f1d1d]">
              <ShieldAlert className="mt-0.5 h-4 w-4 shrink-0 text-[#FC8473]" />
              <div>
                <strong>Access Restricted:</strong> <code>{unauthorizedEmail}</code> is not authorized for HR or IT
                Portal access. Please sign in with an authorized <code>@keithteam.com</code> HR or IT account.
              </div>
            </div>
          )}

          {authError && (
            <div className="rounded-xl border border-amber-300 bg-amber-50 px-4 py-3 text-xs text-amber-900">
              {authError}
            </div>
          )}

          <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-4 text-xs text-gray-600">
            Role-based access separates <strong>HR Team</strong> onboarding intake &amp; history tracking from{' '}
            <strong>IT Admin</strong> provisioning, licensing, Teams Phone assignment, and employee offboarding.
          </div>

          {msalConfigured ? (
            <button
              type="button"
              disabled={loading}
              onClick={() => void signInWithMicrosoft()}
              className="flex w-full items-center justify-center gap-2.5 rounded-xl bg-[#327864] px-5 py-3 text-sm font-bold text-white shadow-sm transition hover:bg-[#286352] disabled:opacity-60"
            >
              <Lock className="h-4 w-4" />
              {loading ? 'Connecting to Microsoft Entra ID…' : 'Sign in with Microsoft 365 (@keithteam.com)'}
            </button>
          ) : (
            <div className="space-y-4">
              <div>
                <p className="mb-2 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wide text-[#536E83]">
                  <Users className="h-3.5 w-3.5" /> HR Team Sign-In
                </p>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-3">
                  {hrProfiles.map((p) => (
                    <button
                      key={p.email}
                      type="button"
                      onClick={() => signInWithAllowlistEmail(p.email)}
                      className="flex flex-col rounded-xl border border-gray-200 bg-white p-3 text-left transition hover:border-[#327864] hover:bg-[#327864]/5"
                    >
                      <span className="text-xs font-bold text-[#4C4256]">{p.displayName}</span>
                      <span className="truncate text-[11px] text-gray-500">{p.email}</span>
                      <span className="mt-1.5 inline-block w-fit rounded-full bg-[#A0DDCF]/60 px-2 py-0.5 text-[10px] font-bold text-[#1f1b24]">
                        HR Team
                      </span>
                    </button>
                  ))}
                </div>
              </div>

              <div className="border-t border-gray-100 pt-3">
                <p className="mb-2 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wide text-[#327864]">
                  <ShieldCheck className="h-3.5 w-3.5" /> IT Admin Sign-In
                </p>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  {itProfiles.map((p) => (
                    <button
                      key={p.email}
                      type="button"
                      onClick={() => signInWithAllowlistEmail(p.email)}
                      className="flex items-center justify-between gap-2 rounded-xl border border-gray-200 bg-white p-3 text-left transition hover:border-[#327864] hover:bg-[#327864]/5"
                    >
                      <div className="min-w-0">
                        <span className="block truncate text-xs font-bold text-[#4C4256]">{p.displayName}</span>
                        <span className="block truncate text-[11px] text-gray-500">{p.email}</span>
                      </div>
                      <span className="shrink-0 rounded-full bg-[#327864] px-2 py-0.5 text-[10px] font-bold text-white">
                        IT Admin
                      </span>
                    </button>
                  ))}
                </div>
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}

function AuthenticatedPortal({ currentUser }: { currentUser: PortalUser }) {
  const { signOut } = usePortalAuth();
  const isAuthenticatedIt = currentUser.role === 'IT';
  const deepLink = useMemo(() => readInitialDeepLink(), []);

  // Strict role-based default tab & deep-link mapping
  const resolveInitialTab = (): PortalTabId => {
    const raw = (deepLink.tab || '').toLowerCase();
    if (!isAuthenticatedIt) {
      if (raw === 'hr-history') return 'hr-history';
      if (raw === 'profile-change') return 'profile-change';
      if (raw === 'temp-leave') return 'temp-leave';
      return 'hr-new-hire';
    }
    if (raw === 'it-history' || raw === 'history') return 'it-history';
    if (raw === 'hr-form' || raw === 'hr-new-hire') return 'hr-new-hire';
    if (raw === 'hr-history') return 'hr-history';
    if (raw === 'profile-change') return 'profile-change';
    if (raw === 'temp-leave') return 'temp-leave';
    if (raw === 'offboard') return 'offboard';
    if (raw === 'no-mfa') return 'no-mfa';
    if (raw === 'drive-access') return 'drive-access';
    if (raw === 'lifecycle-db') return 'lifecycle-db';
    return 'it-queue';
  };

  const [sidebarCollapsed, setSidebarCollapsed] = useState(false);
  const [previewAsHr, setPreviewAsHr] = useState(false);
  const [lastItTab, setLastItTab] = useState<PortalTabId>('it-queue');
  const [activeTab, setActiveTab] = useState<PortalTabId>(resolveInitialTab);
  const [selectedHandoffId, setSelectedHandoffId] = useState<string | null>(
    isAuthenticatedIt ? deepLink.handoffId : null,
  );
  const [editingHrRecord, setEditingHrRecord] = useState<PortalSubmissionRecord | null>(null);
  const [rescheduleTarget, setRescheduleTarget] = useState<PortalSubmissionRecord | null>(null);
  const [itRunMode, setItRunMode] = useState<OffboardRunMode>('LiveWebhook');
  const [hrDryRunMode, setHrDryRunMode] = useState(false);

  const [directory, setDirectory] = useState<EntraUser[]>(FALLBACK_KEITH_USERS);
  const [lifecycleDirectory, setLifecycleDirectory] = useState<LifecycleDirectoryUser[]>([]);
  const [activeTempLeaveCount, setActiveTempLeaveCount] = useState(0);
  const [directorySyncing, setDirectorySyncing] = useState(false);
  const [submissions, setSubmissions] = useState<PortalSubmissionRecord[]>([]);
  const [submissionsLoading, setSubmissionsLoading] = useState(false);
  const [onboardOptions, setOnboardOptions] = useState<OnboardOptionsResponse>(EMPTY_ONBOARD_OPTIONS);
  const [onboardOptionsStatus, setOnboardOptionsStatus] = useState<'loading' | 'live' | 'error'>(
    isAuthenticatedIt ? 'loading' : 'live',
  );
  const [onboardOptionsError, setOnboardOptionsError] = useState<string | null>(null);
  const [onboardOptionsSyncing, setOnboardOptionsSyncing] = useState(false);
  const [noMfaSyncing, setNoMfaSyncing] = useState(false);
  const [activatingMfaEmail, setActivatingMfaEmail] = useState<string | null>(null);
  const [noMfaBanner, setNoMfaBanner] = useState<{
    tone: 'success' | 'error' | 'warn' | 'info';
    text: string;
  } | null>(null);

  const effectiveRole: PortalRole = isAuthenticatedIt && !previewAsHr ? 'IT' : 'HR';

  const refreshLifecycleData = useCallback(async () => {
    const hdrs = {
      Accept: 'application/json',
      'x-keith-user-email': currentUser.email,
      'x-keith-user-role': currentUser.role,
    };
    try {
      const [dirRes, leaveRes] = await Promise.all([
        fetch('/api/lifecycle/directory', { headers: hdrs, cache: 'no-store' }).catch(() => null),
        fetch('/api/temp-leave/records', { headers: hdrs, cache: 'no-store' }).catch(() => null),
      ]);
      if (dirRes && dirRes.ok) {
        const d = (await dirRes.json()) as { ok?: boolean; users?: LifecycleDirectoryUser[] };
        if (d.ok && Array.isArray(d.users) && d.users.length > 0) {
          setLifecycleDirectory(d.users);
        }
      }
      if (leaveRes && leaveRes.ok) {
        const l = (await leaveRes.json()) as { ok?: boolean; records?: Array<{ status?: string }> };
        if (l.ok && Array.isArray(l.records)) {
          setActiveTempLeaveCount(l.records.filter((r) => r.status === 'Active').length);
        }
      }
    } catch {
      /* ignore while offline */
    }
  }, [currentUser.email, currentUser.role]);

  useEffect(() => {
    void refreshLifecycleData();
  }, [refreshLifecycleData, directory]);

  const effectiveLifecycleDirectory = useMemo<LifecycleDirectoryUser[]>(() => {
    if (lifecycleDirectory.length > 0) return lifecycleDirectory;
    return directory.map((u) => ({
      alias: u.alias,
      samAccountName: u.alias,
      name: u.displayName,
      displayName: u.displayName,
      email: u.mail,
      title: u.jobTitle,
      department: u.department,
    }));
  }, [lifecycleDirectory, directory]);

  const refreshDirectory = useCallback(async () => {
    setDirectorySyncing(true);
    try {
      const { users } = await fetchKeithDirectory(true);
      setDirectory(users);
    } catch {
      /* keep current/fallback */
    } finally {
      setDirectorySyncing(false);
    }
  }, []);

  const loadOnboardOptions = useCallback(async (refresh: boolean) => {
    if (!isAuthenticatedIt) return;
    setOnboardOptionsSyncing(true);
    setOnboardOptionsError(null);
    setOnboardOptionsStatus((prev) => (prev === 'live' ? 'live' : 'loading'));
    try {
      const live = await fetchKeithOnboardOptions(refresh);
      setOnboardOptions(live);
      setOnboardOptionsStatus('live');
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Unable to reach /api/onboard-options';
      setOnboardOptionsError(msg);
      setOnboardOptionsStatus((prev) => (prev === 'live' ? 'live' : 'error'));
    } finally {
      setOnboardOptionsSyncing(false);
    }
  }, [isAuthenticatedIt]);

  const refreshSubmissions = useCallback(async () => {
    setSubmissionsLoading(true);
    try {
      const res = await fetch('/api/submissions', {
        method: 'GET',
        headers: {
          Accept: 'application/json',
          'x-keith-user-email': currentUser.email,
          'x-keith-user-role': currentUser.role,
        },
        cache: 'no-store',
      });
      if (!res.ok) return;
      const data = (await res.json()) as { submissions?: PortalSubmissionRecord[] };
      if (Array.isArray(data.submissions)) {
        setSubmissions(data.submissions);
      }
    } catch {
      /* ignore transient fetch failure */
    } finally {
      setSubmissionsLoading(false);
    }
  }, [currentUser.email, currentUser.role]);

  useEffect(() => {
    let active = true;
    fetchKeithDirectory(false)
      .then(({ users }) => {
        if (active) setDirectory(users);
      })
      .catch(() => {
        /* keep fallback */
      });
    return () => {
      active = false;
    };
  }, []);

  useEffect(() => {
    void refreshSubmissions();
  }, [refreshSubmissions]);

  useEffect(() => {
    if (isAuthenticatedIt) {
      void loadOnboardOptions(false);
    }
  }, [isAuthenticatedIt, loadOnboardOptions]);

  // Reset tab safely if authenticated role changes
  useEffect(() => {
    if (currentUser.role === 'HR') {
      setPreviewAsHr(false);
      setActiveTab((prev) => (prev === 'hr-history' || prev === 'profile-change' || prev === 'temp-leave' || prev === 'offboard' ? prev : 'hr-new-hire'));
    }
  }, [currentUser.role]);

  const handleSyncAll = useCallback(async () => {
    await Promise.all([
      refreshDirectory(),
      refreshSubmissions(),
      isAuthenticatedIt ? loadOnboardOptions(true) : Promise.resolve(),
    ]);
  }, [refreshDirectory, refreshSubmissions, isAuthenticatedIt, loadOnboardOptions]);

  const handleRefreshNoMfaMembers = useCallback(async () => {
    if (!isAuthenticatedIt) return;
    setNoMfaSyncing(true);
    setNoMfaBanner(null);
    try {
      const live = await fetchLiveNoMfaMembers(currentUser.email, currentUser.role);
      setOnboardOptions((prev) => ({
        ...prev,
        isLive: true,
        refreshedAt: live.refreshedAt ?? prev.refreshedAt,
        noMfaStagingUsers: live.noMfaStagingUsers,
      }));
      setOnboardOptionsStatus('live');
    } catch (err) {
      setNoMfaBanner({
        tone: 'error',
        text: err instanceof Error ? `Live Entra sync failed: ${err.message}` : 'Unable to refresh No MFA list.',
      });
    } finally {
      setNoMfaSyncing(false);
    }
  }, [isAuthenticatedIt, currentUser.email, currentUser.role]);

  const handleActivateMfa = useCallback(
    async (u: NoMfaStagingUser) => {
      setActivatingMfaEmail(u.email);
      setNoMfaBanner(null);
      try {
        const res = await activateNoMfaUser({
          userId: u.id,
          email: u.email,
          userPrincipalName: u.email,
          displayName: u.displayName,
          isDryRun: itRunMode === 'DryRun',
          callerEmail: currentUser.email,
          callerRole: currentUser.role,
        });

        // Always sync live list from server when provided (zero optimistic false positives)
        if (Array.isArray(res.noMfaStagingUsers)) {
          setOnboardOptions((prev) => ({
            ...prev,
            isLive: true,
            refreshedAt: res.refreshedAt ?? prev.refreshedAt,
            noMfaStagingUsers: res.noMfaStagingUsers ?? prev.noMfaStagingUsers,
          }));
          setOnboardOptionsStatus('live');
        }

        if (res.ok && res.dryRun) {
          setNoMfaBanner({
            tone: 'warn',
            text: `[DRY-RUN] Simulated Activate MFA for ${u.displayName} (${u.email}) — Entra ID group was NOT modified.`,
          });
          return;
        }

        if (res.ok && res.verifiedRemoved === true) {
          const verifiedName = res.removedUser?.displayName || u.displayName;
          const verifiedEmail = res.removedUser?.email || u.email;
          setNoMfaBanner({
            tone: 'success',
            text: `MFA Activated & Verified in Entra ID for ${verifiedName} (${verifiedEmail}) — confirmed removed from No MFA group.`,
          });
          void refreshSubmissions();
          return;
        }

        setNoMfaBanner({
          tone: 'error',
          text: res.error || `Failed to verify MFA activation for ${u.displayName} (${u.email}) in Entra ID.`,
        });
      } catch (err) {
        setNoMfaBanner({
          tone: 'error',
          text: err instanceof Error ? err.message : 'Unable to activate MFA.',
        });
      } finally {
        setActivatingMfaEmail(null);
      }
    },
    [itRunMode, currentUser.email, currentUser.role, refreshSubmissions],
  );

  const handleTogglePreviewAsHr = () => {
    if (!isAuthenticatedIt) return;
    if (!previewAsHr) {
      if (activeTab !== 'hr-new-hire' && activeTab !== 'hr-history' && activeTab !== 'profile-change' && activeTab !== 'temp-leave' && activeTab !== 'offboard') {
        setLastItTab(activeTab);
        setActiveTab('hr-new-hire');
      }
      setPreviewAsHr(true);
    } else {
      setPreviewAsHr(false);
      setActiveTab(lastItTab || 'it-queue');
    }
  };

  const handleSelectTab = (tab: PortalTabId) => {
    if (effectiveRole === 'HR' && tab !== 'hr-new-hire' && tab !== 'hr-history' && tab !== 'profile-change' && tab !== 'temp-leave' && tab !== 'offboard') {
      return;
    }
    setActiveTab(tab);
  };

  const pendingItHandoffs = useMemo(
    () =>
      submissions.filter(
        (s) =>
          s.workflowType === 'Onboarding' &&
          (s.status === 'SentForIT' || String(s.status).toLowerCase() === 'pending_it'),
      ),
    [submissions],
  );

  const allOnboardingSubmissions = useMemo(
    () => submissions.filter((s) => s.workflowType === 'Onboarding'),
    [submissions],
  );

  const noMfaStagingCount = useMemo(
    () => (onboardOptions.isLive ? filterNoMfaStagingUsers(onboardOptions.noMfaStagingUsers).length : 0),
    [onboardOptions.isLive, onboardOptions.noMfaStagingUsers],
  );

  const activeSelectedHandoff = useMemo(
    () => pendingItHandoffs.find((h) => h.handoffId === selectedHandoffId) ?? null,
    [pendingItHandoffs, selectedHandoffId],
  );

  const handleDeleteDryRun = useCallback(
    async (handoffId: string) => {
      if (!isAuthenticatedIt) return;
      try {
        const res = await fetch(`/api/submissions/${encodeURIComponent(handoffId)}`, {
          method: 'DELETE',
          headers: {
            Accept: 'application/json',
            'x-keith-user-email': currentUser.email,
            'x-keith-user-role': currentUser.role,
          },
        });
        if (!res.ok) return;
        setSubmissions((prev) => prev.filter((r) => r.handoffId !== handoffId));
        setSelectedHandoffId((cur) => (cur === handoffId ? null : cur));
      } catch {
        /* ignore transient failure */
      }
    },
    [isAuthenticatedIt, currentUser.email, currentUser.role],
  );

  const handleRecordOffboard = useCallback(
    (record: PortalSubmissionRecord) => {
      setSubmissions((prev) => [record, ...prev.filter((r) => r.handoffId !== record.handoffId)]);
      fetch('/api/submissions', {
        method: 'POST',
        headers: {
          'Content-Type': 'application/json',
          'x-keith-user-email': currentUser.email,
          'x-keith-user-role': currentUser.role,
        },
        body: JSON.stringify(record),
      }).catch(() => {});
    },
    [currentUser.email, currentUser.role],
  );

  const viewMeta = getViewContextMeta(activeTab, Boolean(activeSelectedHandoff));
  const isSyncingAny = directorySyncing || submissionsLoading || onboardOptionsSyncing;
  const isPart2DryRunLocked = activeTab === 'it-queue' && Boolean(activeSelectedHandoff?.isDryRun);
  const showExecutionModeSwitch =
    effectiveRole === 'IT' &&
    ((activeTab === 'it-queue' && Boolean(activeSelectedHandoff)) ||
      activeTab === 'hr-new-hire' ||
      activeTab === 'hr-form' ||
      activeTab === 'profile-change' ||
      activeTab === 'temp-leave' ||
      activeTab === 'offboard' ||
      activeTab === 'no-mfa' ||
      activeTab === 'drive-access');

  const isOffboardView = activeTab === 'offboard';
  const displayedContextRunMode: OffboardRunMode = isPart2DryRunLocked ? 'DryRun' : itRunMode;

  return (
    <div className="flex min-h-screen bg-[#F8FAFC]">
      {/* Executive Collapsible Left Command Sidebar */}
      <PortalSidebar
        currentUser={currentUser}
        effectiveRole={effectiveRole}
        activeTab={activeTab}
        collapsed={sidebarCollapsed}
        onToggleCollapse={() => setSidebarCollapsed((c) => !c)}
        onSelectTab={handleSelectTab}
        onSignOut={() => void signOut()}
        pendingHandoffCount={pendingItHandoffs.length}
        noMfaStagingCount={noMfaStagingCount}
        activeTempLeaveCount={activeTempLeaveCount}
      />

      {/* Right Workspace Column: Slim 56px Context Bar + Natural-Scroll Main Canvas */}
      <div className="flex min-w-0 flex-1 flex-col">
        {/* Slim 56px Sticky Top Context Bar */}
        <header
          data-testid="portal-context-bar"
          className="sticky top-0 z-30 flex h-14 shrink-0 items-center justify-between gap-4 border-b border-gray-200 bg-white/95 px-6 backdrop-blur-xs"
        >
          {/* Left: Section Label + Active View Title */}
          <div className="flex min-w-0 items-center gap-2">
            <span className="shrink-0 text-[11px] font-bold uppercase tracking-[0.12em] text-gray-400">
              {viewMeta.section}
            </span>
            <ChevronRight className="h-3.5 w-3.5 shrink-0 text-gray-300" aria-hidden="true" />
            <h1 className="truncate text-sm font-bold text-[#4C4256]" data-testid="context-bar-title">
              {viewMeta.title}
            </h1>
            {viewMeta.subtitle && (
              <>
                <ChevronRight className="h-3.5 w-3.5 shrink-0 text-gray-300" aria-hidden="true" />
                <span className="truncate rounded-md bg-[#536E83]/12 px-2 py-0.5 text-xs font-semibold text-[#536E83]">
                  {viewMeta.subtitle}
                </span>
              </>
            )}
          </div>

          {/* Right: Preview as HR Toggle + Contextual Mode Switch + Sync AD & M365 */}
          <div className="flex shrink-0 items-center gap-2.5">
            {/* Preview as HR Toggle Pill (Visible ONLY to authenticated IT admins) */}
            {isAuthenticatedIt && (
              <button
                type="button"
                onClick={handleTogglePreviewAsHr}
                data-testid="preview-as-hr-toggle"
                className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-full px-3 py-1.5 text-xs font-bold transition ${
                  previewAsHr
                    ? 'bg-amber-500 text-white shadow-sm ring-2 ring-amber-300/60 hover:bg-amber-600'
                    : 'border border-gray-200 bg-[#F8FAFC] text-[#4C4256] hover:border-[#327864]/40 hover:bg-[#327864]/5'
                }`}
              >
                {previewAsHr ? (
                  <>
                    <EyeOff className="h-3.5 w-3.5" />
                    HR View Preview Active — Exit
                  </>
                ) : (
                  <>
                    <Eye className="h-3.5 w-3.5 text-[#536E83]" />
                    Preview as HR
                  </>
                )}
              </button>
            )}

            {/* Contextual Execution Mode Switch (IT operational views only) */}
            {showExecutionModeSwitch && (
              <div
                role="radiogroup"
                aria-label="Execution Mode"
                data-testid="context-execution-mode-switch"
                className="inline-flex rounded-lg bg-gray-100 p-0.5 text-xs font-semibold"
              >
                <button
                  type="button"
                  role="radio"
                  aria-checked={displayedContextRunMode === 'DryRun'}
                  onClick={() => setItRunMode('DryRun')}
                  className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-md px-2.5 py-1 transition ${
                    displayedContextRunMode === 'DryRun'
                      ? isPart2DryRunLocked
                        ? 'bg-amber-600 text-white shadow-xs'
                        : 'bg-[#536E83] text-white shadow-xs'
                      : 'text-gray-600 hover:text-[#4C4256]'
                  }`}
                >
                  {isPart2DryRunLocked ? <Lock className="h-3.5 w-3.5" /> : <FlaskConical className="h-3.5 w-3.5" />}
                  {isPart2DryRunLocked ? 'Dry-Run Locked' : 'Dry-Run Simulation'}
                </button>
                <button
                  type="button"
                  role="radio"
                  aria-checked={displayedContextRunMode === 'LiveWebhook'}
                  disabled={isPart2DryRunLocked}
                  title={isPart2DryRunLocked ? 'Locked to Dry-Run because this handoff originated as a test simulation' : undefined}
                  onClick={() => setItRunMode('LiveWebhook')}
                  className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-md px-2.5 py-1 transition disabled:cursor-not-allowed disabled:opacity-45 ${
                    displayedContextRunMode === 'LiveWebhook'
                      ? isOffboardView
                        ? 'bg-[#FC8473] text-white shadow-xs'
                        : 'bg-[#327864] text-white shadow-xs'
                      : 'text-gray-600 hover:text-[#4C4256]'
                  }`}
                >
                  <Radio className="h-3.5 w-3.5" />
                  Live Production
                </button>
              </div>
            )}

            {/* Sync AD & M365 Button */}
            <button
              type="button"
              onClick={() => void handleSyncAll()}
              disabled={isSyncingAny}
              data-testid="sync-ad-m365-btn"
              className="inline-flex items-center gap-1.5 whitespace-nowrap rounded-lg border border-gray-200 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] shadow-2xs transition hover:bg-gray-50 disabled:opacity-60"
            >
              <RefreshCw className={`h-3.5 w-3.5 text-[#327864] ${isSyncingAny ? 'animate-spin' : ''}`} />
              <span>Sync AD &amp; M365</span>
            </button>
          </div>
        </header>

        {/* Main Content Canvas */}
        <main className="flex-1">
          <PortalErrorBoundary resetKey={`${activeTab}:${selectedHandoffId ?? ''}:${effectiveRole}`}>
          {/* HR WORKSPACE — New Hire Request (Both HR and IT) */}
          {(activeTab === 'hr-new-hire' || activeTab === 'hr-form') && (
            <HrNewHireWizard
              currentUser={currentUser}
              directory={directory}
              editingSubmission={editingHrRecord}
              isDryRunMode={effectiveRole === 'IT' ? itRunMode === 'DryRun' : hrDryRunMode}
              onChangeDryRunMode={(enabled) => {
                if (effectiveRole === 'IT') {
                  setItRunMode(enabled ? 'DryRun' : 'LiveWebhook');
                } else {
                  setHrDryRunMode(enabled);
                }
              }}
              onCancelEdit={() => setEditingHrRecord(null)}
              onSubmitted={(record) => {
                setEditingHrRecord(null);
                setSubmissions((prev) => [record, ...prev.filter((r) => r.handoffId !== record.handoffId)]);
                void refreshSubmissions();
              }}
              onNavigateHistory={() => setActiveTab('hr-history')}
            />
          )}

          {/* HR WORKSPACE — Submitted Hires & Dates (Both HR and IT) */}
          {activeTab === 'hr-history' && (
            <SubmissionHistoryView
              mode="HR"
              viewerRole={effectiveRole}
              submissions={submissions}
              loading={submissionsLoading}
              onRefresh={() => void refreshSubmissions()}
              onDeleteDryRun={effectiveRole === 'IT' ? handleDeleteDryRun : undefined}
              onRescheduleStartDate={(rec) => setRescheduleTarget(rec)}
              onCreateNewHire={() => {
                setEditingHrRecord(null);
                setActiveTab('hr-new-hire');
              }}
              onEditHrRequest={(rec) => {
                setEditingHrRecord(rec);
                setActiveTab('hr-new-hire');
              }}
              onOpenInItQueue={
                effectiveRole === 'IT'
                  ? (rec) => {
                      setSelectedHandoffId(rec.handoffId);
                      setActiveTab('it-queue');
                    }
                  : undefined
              }
            />
          )}

          {/* IT OPERATIONS — IT Onboarding Queue (Rendered ONLY when effectiveRole === 'IT') */}
          {/* HR & IT SHARED — Automated Employee Profile & Status Change */}
          {activeTab === 'profile-change' && (
            <ProfileChangeWorkspace
              currentUser={currentUser}
              effectiveRole={effectiveRole}
              directory={effectiveLifecycleDirectory}
              runMode={effectiveRole === 'IT' ? itRunMode : 'LiveWebhook'}
              onCompleted={() => {
                void refreshDirectory();
                void refreshLifecycleData();
                void refreshSubmissions();
              }}
            />
          )}

          {/* HR & IT SHARED — Temporary Leave (Freeze & Original Password Restore) */}
          {activeTab === 'temp-leave' && (
            <TempLeaveWorkspace
              currentUser={currentUser}
              effectiveRole={effectiveRole}
              directory={effectiveLifecycleDirectory}
              runMode={effectiveRole === 'IT' ? itRunMode : 'LiveWebhook'}
              onActiveCountChange={setActiveTempLeaveCount}
              onCompleted={() => {
                void refreshLifecycleData();
                void refreshSubmissions();
              }}
            />
          )}

          {effectiveRole === 'IT' && activeTab === 'it-queue' && (
            <ItOnboardingWorkspace
              currentUser={currentUser}
              directory={directory}
              options={onboardOptions}
              optionsStatus={onboardOptionsStatus}
              optionsSyncing={onboardOptionsSyncing}
              optionsError={onboardOptionsError}
              onRefreshOptions={(forceRefresh = true) => {
                void loadOnboardOptions(forceRefresh).then(() => {
                  if (!forceRefresh) {
                    void handleRefreshNoMfaMembers();
                  }
                });
              }}
              pendingHandoffs={pendingItHandoffs}
              allOnboardingSubmissions={allOnboardingSubmissions}
              selectedHandoffId={selectedHandoffId}
              onSelectHandoffId={setSelectedHandoffId}
              runMode={itRunMode}
              onDeleteDryRun={handleDeleteDryRun}
              onRescheduleStartDate={(rec) => setRescheduleTarget(rec)}
              onNavigateNewHire={() => {
                setEditingHrRecord(null);
                setActiveTab('hr-new-hire');
              }}
              onNavigateNoMfa={() => setActiveTab('no-mfa')}
              onCompleted={(record) => {
                if (!record.isDryRun || activeSelectedHandoff?.isDryRun) {
                  setSelectedHandoffId(null);
                }
                setSubmissions((prev) => [record, ...prev.filter((r) => r.handoffId !== record.handoffId)]);
                void refreshSubmissions();
                // Step 7 of Invoke-KeithPortalProvisioning.ps1 already ran Export-KeithOnboardOptions.ps1;
                // fetch cached /api/onboard-options (without ?refresh=1) + live No-MFA members to avoid blocking :8765.
                void loadOnboardOptions(false).then(() => {
                  if (!record.isDryRun) {
                    void handleRefreshNoMfaMembers();
                  }
                });
              }}
            />
          )}

          {/* IT OPERATIONS — Employee Offboarding (Rendered ONLY when effectiveRole === 'IT') */}
          {activeTab === 'offboard' && (
            <div className="mx-auto max-w-[1440px] px-6 py-6">
              <KeithOffboardModal
                inline
                portalEmbedded
                usersList={directory}
                defaultSubmitter={currentUser.email}
                authenticatedEmail={currentUser.email}
                authenticatedName={currentUser.displayName}
                defaultRunMode={effectiveRole === 'IT' ? itRunMode : 'LiveWebhook'}
                runMode={effectiveRole === 'IT' ? itRunMode : 'LiveWebhook'}
                onChangeRunMode={effectiveRole === 'IT' ? setItRunMode : undefined}
                onRecordSubmission={handleRecordOffboard}
                onLiveJobFinished={() => {
                  void refreshSubmissions();
                  // Invoke-KeithOffboard.ps1 Stage 10 already refreshes onboard-options.json;
                  // pull cached /api/onboard-options (WITHOUT ?refresh=1) + IT-only No-MFA refresh.
                  void loadOnboardOptions(false).then(() => {
                    if (effectiveRole === 'IT') {
                      void handleRefreshNoMfaMembers();
                    }
                  });
                }}
              />
            </div>
          )}

          {/* IT OPERATIONS — No-MFA PC Staging (Rendered ONLY when effectiveRole === 'IT') */}
          {effectiveRole === 'IT' && activeTab === 'no-mfa' && (
            <NoMfaStagingView
              options={onboardOptions}
              syncing={noMfaSyncing || onboardOptionsSyncing}
              runMode={itRunMode}
              activatingMfaEmail={activatingMfaEmail}
              statusBanner={noMfaBanner}
              onRefresh={handleRefreshNoMfaMembers}
              onActivateMfa={handleActivateMfa}
            />
          )}

          {/* IT OPERATIONS — Network Drive Access (Rendered ONLY when effectiveRole === 'IT') */}
          {effectiveRole === 'IT' && activeTab === 'drive-access' && (
            <DriveAccessView
              usersList={directory}
              currentUser={currentUser}
              runMode={itRunMode}
              onAuditRecorded={() => void refreshSubmissions()}
            />
          )}

          {/* IT OPERATIONS — Lifecycle Database Viewer (Rendered ONLY when effectiveRole === 'IT') */}
          {effectiveRole === 'IT' && activeTab === 'lifecycle-db' && (
            <LifecycleDatabaseView currentUser={currentUser} />
          )}

          {/* GOVERNANCE — Audit Ledger & History (Rendered ONLY when effectiveRole === 'IT') */}
          {effectiveRole === 'IT' && activeTab === 'it-history' && (
            <SubmissionHistoryView
              mode="IT"
              viewerRole="IT"
              submissions={submissions}
              loading={submissionsLoading}
              onRefresh={() => void refreshSubmissions()}
              onDeleteDryRun={handleDeleteDryRun}
              onRescheduleStartDate={(rec) => setRescheduleTarget(rec)}
              onOpenInItQueue={(rec) => {
                setSelectedHandoffId(rec.handoffId);
                setActiveTab('it-queue');
              }}
            />
          )}
          </PortalErrorBoundary>
        </main>
      </div>

      {/* 1-Click Start Date Rescheduler Modal (HR & IT) */}
      <RescheduleStartDateModal
        submission={rescheduleTarget}
        currentUser={currentUser}
        onClose={() => setRescheduleTarget(null)}
        onRescheduled={(updated) => {
          setSubmissions((prev) => [
            updated,
            ...prev.filter((r) => r.handoffId !== updated.handoffId),
          ]);
          void refreshSubmissions();
        }}
      />
    </div>
  );
}

function PortalGate() {
  const { user } = usePortalAuth();
  if (!user) return <SignInScreen />;
  return <AuthenticatedPortal currentUser={user} />;
}

export default function App() {
  return (
    <PortalAuthProvider>
      <PortalGate />
    </PortalAuthProvider>
  );
}
