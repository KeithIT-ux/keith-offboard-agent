import { useCallback, useEffect, useMemo, useState } from 'react';
import {
  CheckCircle2,
  Database,
  Download,
  HardDrive,
  History,
  Laptop,
  RefreshCw,
  Search,
  ShieldAlert,
  ShieldCheck,
  Users,
  X,
} from 'lucide-react';
import type { PortalUser } from '../types/portal';

interface DbEmployeeRow {
  email: string;
  previousEmail: string;
  alias: string;
  accountMode: string;
  lifecycleStatus: string;
  displayName: string;
  title: string;
  licensesCerts: string;
  department: string;
  officeLocation: string;
  managerName: string;
  managerEmail: string;
  licenseTier: string;
  licenseAssignedDate: string;
  mfaEnabled: string;
  inNoMfaStagingGroup: boolean;
  teamsPhoneNumber: string;
  phoneSystems: string;
  audioConferencing: string;
  m365GroupsJson: string;
  offboardMailboxAction: string;
  offboardForwardTo: string;
  startDate: string;
  pcAssigned: string;
  officeFob: string;
  officeKeys: string;
  provideComputer: string;
  provideRemoteWorkstation: string;
  remoteLocation: string;
  shippingAddress: string;
  otherEquipment: string;
  fieldCrew: string;
  personalEmail: string;
  installMobileApps: string;
  orientationMode: string;
  networkDrivesJson: string;
  offboardBackupAction: string;
  hrNotes: string;
  lastHandoffId: string;
  updatedAtUtc: string;
  syncVerified: boolean;
  needsImmediateSync: boolean;
  syncSummary: string;
  lastVerifiedUtc: string;
  lastSyncError: string;
}

interface ReconRow {
  logId: number;
  runId: string;
  triggerSource: string;
  employeeEmail: string;
  collection: string;
  docId: string;
  operation: string;
  driftBeforeJson: string;
  patchedAfterJson: string;
  verifiedReadBack: boolean;
  createdAtUtc: string;
}

interface AuditRow {
  auditId: number;
  handoffId: string;
  workflowType: string;
  employeeEmail: string;
  attributeName: string;
  beforeValue: string;
  afterValue: string;
  verificationSummary: string;
  recordedAtUtc: string;
}

interface OverviewPayload {
  ok: boolean;
  serverFqdn: string;
  databaseName: string;
  counts: {
    activeEmployees: number;
    terminatedEmployees: number;
    totalEmployees: number;
    lifecycleEvents: number;
    m365Questions: number;
    nonM365Questions: number;
    attributeAudit: number;
    drivePermissions: number;
    mobileAssets: number;
    reconciliationLogs: number;
  };
  watermark: {
    lastSyncVersion: number;
    lastFullAuditUtc: string;
    lastRunUtc: string;
    lastStatus: string;
  };
  syncHealth: {
    verified: number;
    unverified: number;
    pending: number;
    errors: number;
  };
  employees: DbEmployeeRow[];
  recentReconciliations: ReconRow[];
  recentAudit: AuditRow[];
  error?: string;
}

interface EmployeeDetailPayload {
  ok: boolean;
  m365Questions: Array<{ handoffId: string; workflowType: string; category: string; questionLabel: string; answerText: string; capturedAtUtc: string }>;
  nonM365Questions: Array<{ handoffId: string; workflowType: string; category: string; questionLabel: string; answerText: string; capturedAtUtc: string }>;
  attributeAudit: AuditRow[];
  drivePermissions: Array<{ handoffId: string; driveLetter: string; driveLabel: string; adGroupName: string; sensitivity: string; actionTaken: string; updatedAtUtc: string }>;
  mobileAssets: Array<{ handoffId: string; deviceType: string; phoneNumber: string; simNumber: string; imei: string; manufacturer: string; model: string; assetStatus: string }>;
  reconciliationLog: ReconRow[];
  error?: string;
}

type DbSubTab = 'm365' | 'non_m365' | 'audit' | 'sync';

function parseJsonStringArray(raw?: string): string[] {
  if (!raw || raw === '[]') return [];
  try {
    const parsed = JSON.parse(raw);
    return Array.isArray(parsed) ? parsed.map((v) => String(v)).filter(Boolean) : [];
  } catch {
    return [];
  }
}

function fmtUtc(iso?: string): string {
  if (!iso) return '—';
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  return d.toLocaleString('en-US', {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
  });
}

function csvEscape(val: unknown): string {
  const s = String(val ?? '');
  return /[",\r\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

export interface LifecycleDatabaseViewProps {
  currentUser: PortalUser;
}

export default function LifecycleDatabaseView({ currentUser }: LifecycleDatabaseViewProps) {
  const [data, setData] = useState<OverviewPayload | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [subTab, setSubTab] = useState<DbSubTab>('m365');
  const [statusFilter, setStatusFilter] = useState<'Active' | 'Terminated' | 'All'>('Active');
  const [nonM365Chip, setNonM365Chip] = useState<'all' | 'drives' | 'fobKeys' | 'equip'>('all');
  const [search, setSearch] = useState('');
  const [reconciling, setReconciling] = useState(false);
  const [reconcileBanner, setReconcileBanner] = useState<string | null>(null);

  const [selectedEmp, setSelectedEmp] = useState<DbEmployeeRow | null>(null);
  const [detail, setDetail] = useState<EmployeeDetailPayload | null>(null);
  const [detailLoading, setDetailLoading] = useState(false);

  const authHeaders = useMemo(
    () => ({
      'x-keith-user-email': currentUser.email,
      'x-keith-user-role': 'IT',
    }),
    [currentUser.email],
  );

  const loadOverview = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const res = await fetch('/api/lifecycle-db/overview', { headers: authHeaders });
      const json = (await res.json()) as OverviewPayload;
      if (!res.ok || !json.ok) {
        throw new Error(json.error || `HTTP ${res.status}`);
      }
      setData(json);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unable to load KeithPeopleLifecycleDB.');
    } finally {
      setLoading(false);
    }
  }, [authHeaders]);

  useEffect(() => {
    void loadOverview();
  }, [loadOverview]);

  const openEmployeeDrawer = async (emp: DbEmployeeRow) => {
    setSelectedEmp(emp);
    setDetail(null);
    setDetailLoading(true);
    try {
      const res = await fetch(`/api/lifecycle-db/employee?email=${encodeURIComponent(emp.email)}`, {
        headers: authHeaders,
      });
      const json = (await res.json()) as EmployeeDetailPayload;
      if (res.ok && json.ok) {
        setDetail(json);
      }
    } finally {
      setDetailLoading(false);
    }
  };

  const handleRunReconcile = async (fullAudit: boolean) => {
    setReconciling(true);
    setReconcileBanner(null);
    try {
      const res = await fetch('/api/lifecycle-db/reconcile', {
        method: 'POST',
        headers: { ...authHeaders, 'Content-Type': 'application/json' },
        body: JSON.stringify({ fullAudit }),
      });
      const json = await res.json();
      if (!res.ok || !json.ok) {
        throw new Error(json.error || `HTTP ${res.status}`);
      }
      setReconcileBanner(
        `Sync Run ${json.runId} completed: Checked ${json.checked} employee(s), Repaired ${json.repaired} drift item(s) (Watermark ${json.watermark}).`,
      );
      await loadOverview();
    } catch (err) {
      setReconcileBanner(`Reconciler error: ${err instanceof Error ? err.message : 'Unknown error'}`);
    } finally {
      setReconciling(false);
    }
  };

  const filteredEmployees = useMemo(() => {
    if (!data) return [];
    const q = search.trim().toLowerCase();
    return data.employees.filter((e) => {
      if (statusFilter === 'Active' && e.lifecycleStatus === 'Terminated') return false;
      if (statusFilter === 'Terminated' && e.lifecycleStatus !== 'Terminated') return false;
      if (subTab === 'non_m365') {
        const drives = parseJsonStringArray(e.networkDrivesJson);
        if (nonM365Chip === 'drives' && drives.length === 0) return false;
        if (nonM365Chip === 'fobKeys' && !e.officeFob && !e.officeKeys) return false;
        if (
          nonM365Chip === 'equip' &&
          (!e.otherEquipment || e.otherEquipment.toLowerCase() === 'not applicable') &&
          e.provideRemoteWorkstation !== 'Yes'
        ) {
          return false;
        }
      }
      if (!q) return true;
      const hay = [
        e.displayName,
        e.email,
        e.title,
        e.licensesCerts,
        e.department,
        e.officeLocation,
        e.managerName,
        e.licenseTier,
        e.teamsPhoneNumber,
        e.pcAssigned,
        e.officeFob,
        e.officeKeys,
        e.otherEquipment,
        e.remoteLocation,
        e.networkDrivesJson,
      ]
        .join(' ')
        .toLowerCase();
      return hay.includes(q);
    });
  }, [data, search, statusFilter, subTab, nonM365Chip]);

  const filteredAudit = useMemo(() => {
    if (!data) return [];
    const q = search.trim().toLowerCase();
    if (!q) return data.recentAudit;
    return data.recentAudit.filter((a) =>
      `${a.employeeEmail} ${a.workflowType} ${a.attributeName} ${a.beforeValue} ${a.afterValue} ${a.handoffId}`
        .toLowerCase()
        .includes(q),
    );
  }, [data, search]);

  const filteredRecon = useMemo(() => {
    if (!data) return [];
    const q = search.trim().toLowerCase();
    if (!q) return data.recentReconciliations;
    return data.recentReconciliations.filter((r) =>
      `${r.employeeEmail} ${r.collection} ${r.operation} ${r.triggerSource} ${r.driftBeforeJson} ${r.patchedAfterJson}`
        .toLowerCase()
        .includes(q),
    );
  }, [data, search]);

  const exportCsv = () => {
    if (!data) return;
    const headers =
      subTab === 'm365'
        ? [
            'DisplayName',
            'Email',
            'Status',
            'Title',
            'LicensesCerts',
            'Department',
            'OfficeLocation',
            'ManagerName',
            'ManagerEmail',
            'LicenseTier',
            'MfaEnabled',
            'TeamsPhone',
            'PhoneSystems',
            'SyncVerified',
          ]
        : [
            'DisplayName',
            'Email',
            'Status',
            'StartDate',
            'PcAssigned',
            'OfficeLocation',
            'OfficeFob',
            'OfficeKeys',
            'ProvideComputer',
            'ProvideRemoteWorkstation',
            'RemoteLocation',
            'OtherEquipment',
            'FieldCrew',
            'InstallMobileApps',
            'OrientationMode',
            'NetworkDrives',
            'PersonalEmail',
            'ShippingAddress',
          ];

    const rows = filteredEmployees.map((e) =>
      subTab === 'm365'
        ? [
            e.displayName,
            e.email,
            e.lifecycleStatus,
            e.title,
            e.licensesCerts,
            e.department,
            e.officeLocation,
            e.managerName,
            e.managerEmail,
            e.licenseTier,
            e.mfaEnabled,
            e.teamsPhoneNumber,
            e.phoneSystems,
            e.syncVerified ? 'Yes' : 'No',
          ]
        : [
            e.displayName,
            e.email,
            e.lifecycleStatus,
            e.startDate,
            e.pcAssigned,
            e.officeLocation,
            e.officeFob,
            e.officeKeys,
            e.provideComputer,
            e.provideRemoteWorkstation,
            e.remoteLocation,
            e.otherEquipment,
            e.fieldCrew,
            e.installMobileApps,
            e.orientationMode,
            parseJsonStringArray(e.networkDrivesJson).join('; '),
            e.personalEmail,
            e.shippingAddress,
          ],
    );

    const csv = [headers.map(csvEscape).join(','), ...rows.map((r) => r.map(csvEscape).join(','))].join('\r\n');
    const blob = new Blob([csv], { type: 'text/csv;charset=utf-8;' });
    const url = URL.createObjectURL(blob);
    const a = document.createElement('a');
    a.href = url;
    a.download = `KeithPeopleLifecycleDB-${subTab}-${new Date().toISOString().slice(0, 10)}.csv`;
    a.click();
    URL.revokeObjectURL(url);
  };

  return (
    <div className="space-y-5">
      {/* Header Banner */}
      <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-xs">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div>
            <div className="flex items-center gap-2">
              <span className="inline-flex h-9 w-9 items-center justify-center rounded-xl bg-[#327864]/10 text-[#327864]">
                <Database className="h-5 w-5" />
              </span>
              <div>
                <h2 className="text-lg font-bold text-[#4C4256]">KEITH People Lifecycle Database (Azure SQL)</h2>
                <p className="text-xs text-gray-500">
                  Live read-only explorer for{' '}
                  <span className="font-mono font-semibold text-[#327864]">
                    {data?.serverFqdn || 'keith-lifecycle-sql.database.windows.net'} / {data?.databaseName || 'KeithPeopleLifecycleDB'}
                  </span>{' '}
                  · Strictly split into <span className="font-mono font-semibold">m365.*</span> and{' '}
                  <span className="font-mono font-semibold">non_m365.*</span>
                </p>
              </div>
            </div>
          </div>

          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={() => void loadOverview()}
              disabled={loading}
              className="inline-flex items-center gap-1.5 rounded-xl border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:border-[#327864] hover:text-[#327864] disabled:opacity-50"
            >
              <RefreshCw className={`h-3.5 w-3.5 ${loading ? 'animate-spin' : ''}`} />
              Refresh
            </button>
            {(subTab === 'm365' || subTab === 'non_m365') && (
              <button
                type="button"
                onClick={exportCsv}
                disabled={!data}
                className="inline-flex items-center gap-1.5 rounded-xl border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:border-[#327864] hover:text-[#327864] disabled:opacity-50"
              >
                <Download className="h-3.5 w-3.5" />
                Export CSV
              </button>
            )}
            <button
              type="button"
              onClick={() => void handleRunReconcile(true)}
              disabled={reconciling}
              className="inline-flex items-center gap-1.5 rounded-xl bg-[#327864] px-3.5 py-1.5 text-xs font-bold text-white shadow-xs hover:bg-[#286150] disabled:opacity-50"
            >
              <ShieldCheck className={`h-3.5 w-3.5 ${reconciling ? 'animate-pulse' : ''}`} />
              {reconciling ? 'Syncing AD Drives & Firebase…' : 'Run Live Sync & AD Check'}
            </button>
          </div>
        </div>

        {reconcileBanner && (
          <div className="mt-3 flex items-center justify-between rounded-xl border border-[#327864]/30 bg-[#327864]/5 px-3.5 py-2 text-xs font-medium text-[#1f1b24]">
            <span>{reconcileBanner}</span>
            <button type="button" onClick={() => setReconcileBanner(null)} className="text-gray-400 hover:text-gray-700">
              <X className="h-3.5 w-3.5" />
            </button>
          </div>
        )}

        {error && (
          <div className="mt-3 rounded-xl border border-red-200 bg-red-50 px-3.5 py-2.5 text-xs font-medium text-red-700">
            {error}
          </div>
        )}

        {/* KPI Cards */}
        {data && (
          <div className="mt-4 grid grid-cols-2 gap-3 lg:grid-cols-5">
            <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
              <p className="text-[10.5px] font-semibold uppercase tracking-wide text-gray-500">Employees Tracked</p>
              <p className="mt-1 text-xl font-extrabold text-[#4C4256]">{data.counts.totalEmployees}</p>
              <p className="text-[11px] text-gray-500">
                <span className="font-semibold text-[#327864]">{data.counts.activeEmployees} Active</span> · {data.counts.terminatedEmployees} Terminated
              </p>
            </div>
            <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
              <p className="text-[10.5px] font-semibold uppercase tracking-wide text-gray-500">Firebase Sync Health</p>
              <p className="mt-1 flex items-center gap-1.5 text-xl font-extrabold text-[#327864]">
                {data.syncHealth.errors === 0 ? (
                  <CheckCircle2 className="h-5 w-5 text-[#327864]" />
                ) : (
                  <ShieldAlert className="h-5 w-5 text-[#FC8473]" />
                )}
                {data.syncHealth.verified} / {data.counts.totalEmployees}
              </p>
              <p className="text-[11px] text-gray-500">
                Errors: <span className="font-semibold">{data.syncHealth.errors}</span> · Watermark #{data.watermark.lastSyncVersion}
              </p>
            </div>
            <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
              <p className="text-[10.5px] font-semibold uppercase tracking-wide text-gray-500">Form Q&A Logged</p>
              <p className="mt-1 text-xl font-extrabold text-[#4C4256]">
                {data.counts.m365Questions + data.counts.nonM365Questions}
              </p>
              <p className="text-[11px] text-gray-500">
                {data.counts.m365Questions} M365 · {data.counts.nonM365Questions} Non-M365
              </p>
            </div>
            <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
              <p className="text-[10.5px] font-semibold uppercase tracking-wide text-gray-500">Live AD Drive Grants</p>
              <p className="mt-1 text-xl font-extrabold text-[#4C4256]">{data.counts.drivePermissions}</p>
              <p className="text-[11px] text-gray-500">Verified across A:–Y: AD Groups</p>
            </div>
            <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
              <p className="text-[10.5px] font-semibold uppercase tracking-wide text-gray-500">Last Auto-Sync</p>
              <p className="mt-1 text-xs font-bold text-[#4C4256]">{fmtUtc(data.watermark.lastRunUtc)}</p>
              <p className="mt-0.5 truncate text-[10.5px] text-gray-500" title={data.watermark.lastStatus}>
                {data.watermark.lastStatus || 'Ready'}
              </p>
            </div>
          </div>
        )}
      </div>

      {/* Sub-Tabs & Search Toolbar */}
      <div className="rounded-2xl border border-gray-200 bg-white shadow-xs">
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-gray-200 px-5 py-3">
          <div className="flex flex-wrap items-center gap-1.5">
            {(
              [
                { id: 'm365', label: 'M365 State', icon: Users },
                { id: 'non_m365', label: 'Non-M365 Assets & Drives', icon: Laptop },
                { id: 'audit', label: `Attribute Audit (${data?.counts.attributeAudit ?? 0})`, icon: History },
                { id: 'sync', label: `Firebase Sync Log (${data?.counts.reconciliationLogs ?? 0})`, icon: ShieldCheck },
              ] as const
            ).map((t) => {
              const Icon = t.icon;
              const active = subTab === t.id;
              return (
                <button
                  key={t.id}
                  type="button"
                  onClick={() => setSubTab(t.id)}
                  className={`inline-flex items-center gap-1.5 rounded-xl px-3 py-1.5 text-xs font-bold transition ${
                    active ? 'bg-[#327864] text-white shadow-xs' : 'bg-gray-100 text-[#4C4256] hover:bg-gray-200'
                  }`}
                >
                  <Icon className="h-3.5 w-3.5" />
                  {t.label}
                </button>
              );
            })}
          </div>

          <div className="flex flex-wrap items-center gap-2">
            {(subTab === 'm365' || subTab === 'non_m365') && (
              <div className="inline-flex rounded-xl bg-gray-100 p-0.5 text-xs">
                {(['Active', 'Terminated', 'All'] as const).map((st) => (
                  <button
                    key={st}
                    type="button"
                    onClick={() => setStatusFilter(st)}
                    className={`rounded-lg px-2.5 py-1 font-semibold transition ${
                      statusFilter === st ? 'bg-white text-[#327864] shadow-xs' : 'text-gray-600 hover:text-[#4C4256]'
                    }`}
                  >
                    {st}
                  </button>
                ))}
              </div>
            )}

            <div className="relative">
              <Search className="pointer-events-none absolute left-2.5 top-2 h-3.5 w-3.5 text-gray-400" />
              <input
                type="text"
                value={search}
                onChange={(e) => setSearch(e.target.value)}
                placeholder="Search name, email, drive, fob, PC…"
                className="w-60 rounded-xl border border-gray-300 bg-white py-1.5 pl-8 pr-3 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
              />
            </div>
          </div>
        </div>

        {subTab === 'non_m365' && (
          <div className="flex flex-wrap items-center gap-1.5 border-b border-gray-100 bg-[#F8FAFC] px-5 py-2 text-[11px]">
            <span className="font-semibold text-gray-500">Quick Filter:</span>
            {(
              [
                { id: 'all', label: 'All Rows' },
                { id: 'drives', label: 'Has AD Network Drives (A:–Y:)' },
                { id: 'fobKeys', label: 'Has Office Fob / Keys' },
                { id: 'equip', label: 'Has Extra Equipment / Remote WS' },
              ] as const
            ).map((chip) => (
              <button
                key={chip.id}
                type="button"
                onClick={() => setNonM365Chip(chip.id)}
                className={`rounded-full border px-2.5 py-0.5 font-semibold transition ${
                  nonM365Chip === chip.id
                    ? 'border-[#327864] bg-[#327864] text-white'
                    : 'border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]'
                }`}
              >
                {chip.label}
              </button>
            ))}
            <span className="ml-auto text-gray-500">
              Showing <strong className="text-[#4C4256]">{filteredEmployees.length}</strong> record(s) · Click any row for full SQL details
            </span>
          </div>
        )}

        {/* Table Body */}
        <div className="overflow-x-auto">
          {loading && !data ? (
            <div className="p-10 text-center text-xs text-gray-500">Loading KeithPeopleLifecycleDB from Azure SQL…</div>
          ) : subTab === 'm365' ? (
            <table className="min-w-full divide-y divide-gray-200 text-left text-xs">
              <thead className="bg-[#F8FAFC] text-[10.5px] font-bold uppercase tracking-wide text-gray-500">
                <tr>
                  <th className="px-4 py-3">Employee</th>
                  <th className="px-4 py-3">Title & Certs</th>
                  <th className="px-4 py-3">Dept & Office</th>
                  <th className="px-4 py-3">Supervisor</th>
                  <th className="px-4 py-3">M365 License & MFA</th>
                  <th className="px-4 py-3">Teams Phone</th>
                  <th className="px-4 py-3">Firebase Sync</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {filteredEmployees.map((emp) => (
                  <tr
                    key={emp.email}
                    onClick={() => void openEmployeeDrawer(emp)}
                    className="cursor-pointer transition hover:bg-[#327864]/5"
                  >
                    <td className="px-4 py-2.5">
                      <div className="flex items-center gap-1.5">
                        <span className="font-bold text-[#4C4256]">{emp.displayName || emp.email}</span>
                        <span
                          className={`rounded-full px-1.5 py-0.5 text-[10px] font-bold ${
                            emp.lifecycleStatus === 'Terminated'
                              ? 'bg-gray-200 text-gray-600'
                              : emp.lifecycleStatus === 'OnLeave'
                              ? 'bg-amber-100 text-amber-800'
                              : 'bg-[#327864]/15 text-[#327864]'
                          }`}
                        >
                          {emp.lifecycleStatus}
                        </span>
                      </div>
                      <p className="font-mono text-[11px] text-gray-500">{emp.email}</p>
                    </td>
                    <td className="px-4 py-2.5">
                      <p className="font-medium text-[#1f1b24]">{emp.title || '—'}</p>
                      {emp.licensesCerts && (
                        <span className="mt-0.5 inline-block rounded bg-[#4C4256]/10 px-1.5 py-0.5 font-mono text-[10px] font-semibold text-[#4C4256]">
                          {emp.licensesCerts}
                        </span>
                      )}
                    </td>
                    <td className="px-4 py-2.5">
                      <p className="font-medium text-[#1f1b24]">{emp.department || '—'}</p>
                      <p className="text-[11px] text-gray-500">{emp.officeLocation || '—'}</p>
                    </td>
                    <td className="px-4 py-2.5 text-[#1f1b24]">{emp.managerName || '—'}</td>
                    <td className="px-4 py-2.5">
                      <p className="text-[11.5px] font-medium text-[#1f1b24]">{emp.licenseTier || '—'}</p>
                      <span
                        className={`inline-block rounded px-1.5 py-0.5 text-[10px] font-bold ${
                          emp.inNoMfaStagingGroup || emp.mfaEnabled === 'No'
                            ? 'bg-amber-100 text-amber-800'
                            : 'bg-emerald-50 text-emerald-700'
                        }`}
                      >
                        MFA: {emp.inNoMfaStagingGroup ? 'No-MFA Staging' : emp.mfaEnabled || 'Yes'}
                      </span>
                    </td>
                    <td className="px-4 py-2.5">
                      <p className="font-mono text-[11px] text-[#1f1b24]">{emp.teamsPhoneNumber || '—'}</p>
                      {emp.phoneSystems && (
                        <p className="text-[10.5px] text-gray-500">Phone: {emp.phoneSystems}</p>
                      )}
                    </td>
                    <td className="px-4 py-2.5">
                      {emp.syncVerified ? (
                        <span className="inline-flex items-center gap-1 rounded-full bg-emerald-50 px-2 py-0.5 text-[10.5px] font-bold text-emerald-700">
                          <CheckCircle2 className="h-3 w-3" /> Verified
                        </span>
                      ) : (
                        <span className="inline-flex items-center gap-1 rounded-full bg-amber-100 px-2 py-0.5 text-[10.5px] font-bold text-amber-800">
                          Pending
                        </span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : subTab === 'non_m365' ? (
            <table className="min-w-full divide-y divide-gray-200 text-left text-xs">
              <thead className="bg-[#F8FAFC] text-[10.5px] font-bold uppercase tracking-wide text-gray-500">
                <tr>
                  <th className="px-4 py-3">Employee</th>
                  <th className="px-4 py-3">PC / Computer</th>
                  <th className="px-4 py-3">Fob & Office Keys</th>
                  <th className="px-4 py-3">Remote & Equipment</th>
                  <th className="px-4 py-3">Field / Mobile / Orientation</th>
                  <th className="px-4 py-3">Live AD Network Drives (A:–Y:)</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {filteredEmployees.map((emp) => {
                  const drives = parseJsonStringArray(emp.networkDrivesJson);
                  return (
                    <tr
                      key={emp.email}
                      onClick={() => void openEmployeeDrawer(emp)}
                      className="cursor-pointer transition hover:bg-[#327864]/5"
                    >
                      <td className="px-4 py-2.5">
                        <p className="font-bold text-[#4C4256]">{emp.displayName || emp.email}</p>
                        <p className="font-mono text-[11px] text-gray-500">{emp.email}</p>
                        {emp.startDate && <p className="text-[10.5px] text-gray-400">Start: {emp.startDate}</p>}
                      </td>
                      <td className="px-4 py-2.5">
                        <p className="font-mono text-[11.5px] font-semibold text-[#1f1b24]">{emp.pcAssigned || '—'}</p>
                        {emp.provideComputer && (
                          <p className="text-[10.5px] text-gray-500">Provide PC: {emp.provideComputer}</p>
                        )}
                      </td>
                      <td className="px-4 py-2.5">
                        <p className="text-[#1f1b24]">
                          <span className="text-gray-400">Fob:</span>{' '}
                          <span className="font-semibold">{emp.officeFob || '—'}</span>
                        </p>
                        <p className="text-[#1f1b24]">
                          <span className="text-gray-400">Keys:</span>{' '}
                          <span className="font-semibold">{emp.officeKeys || '—'}</span>
                        </p>
                      </td>
                      <td className="px-4 py-2.5">
                        <p className="text-[#1f1b24]">{emp.otherEquipment || '—'}</p>
                        {(emp.provideRemoteWorkstation || emp.remoteLocation) && (
                          <p className="text-[10.5px] text-gray-500">
                            Remote WS: {emp.provideRemoteWorkstation || '—'}
                            {emp.remoteLocation ? ` · ${emp.remoteLocation}` : ''}
                          </p>
                        )}
                      </td>
                      <td className="px-4 py-2.5">
                        <div className="flex flex-wrap gap-1">
                          {emp.fieldCrew && (
                            <span className="rounded bg-gray-100 px-1.5 py-0.5 text-[10px] font-semibold text-gray-700">
                              Field: {emp.fieldCrew}
                            </span>
                          )}
                          {emp.installMobileApps && (
                            <span className="rounded bg-gray-100 px-1.5 py-0.5 text-[10px] font-semibold text-gray-700">
                              Phone Apps: {emp.installMobileApps}
                            </span>
                          )}
                          {emp.orientationMode && (
                            <span className="rounded bg-[#327864]/10 px-1.5 py-0.5 text-[10px] font-semibold text-[#327864]">
                              {emp.orientationMode}
                            </span>
                          )}
                          {!emp.fieldCrew && !emp.installMobileApps && !emp.orientationMode && (
                            <span className="text-gray-400">—</span>
                          )}
                        </div>
                      </td>
                      <td className="px-4 py-2.5">
                        {drives.length > 0 ? (
                          <div className="flex flex-wrap gap-1">
                            {drives.map((d) => (
                              <span
                                key={d}
                                className="inline-flex items-center gap-1 rounded-md bg-[#327864]/10 px-1.5 py-0.5 text-[10px] font-bold text-[#327864]"
                              >
                                <HardDrive className="h-2.5 w-2.5" />
                                {d}
                              </span>
                            ))}
                          </div>
                        ) : (
                          <span className="text-[11px] text-gray-400">Standard GPO Only</span>
                        )}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          ) : subTab === 'audit' ? (
            <table className="min-w-full divide-y divide-gray-200 text-left text-xs">
              <thead className="bg-[#F8FAFC] text-[10.5px] font-bold uppercase tracking-wide text-gray-500">
                <tr>
                  <th className="px-4 py-3">Timestamp</th>
                  <th className="px-4 py-3">Employee</th>
                  <th className="px-4 py-3">Workflow</th>
                  <th className="px-4 py-3">Attribute</th>
                  <th className="px-4 py-3">Before</th>
                  <th className="px-4 py-3">After</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {filteredAudit.map((a) => (
                  <tr key={a.auditId} className="hover:bg-[#F8FAFC]">
                    <td className="whitespace-nowrap px-4 py-2.5 text-[11px] text-gray-500">{fmtUtc(a.recordedAtUtc)}</td>
                    <td className="px-4 py-2.5 font-mono text-[11px] font-semibold text-[#4C4256]">{a.employeeEmail}</td>
                    <td className="px-4 py-2.5">{a.workflowType}</td>
                    <td className="px-4 py-2.5 font-semibold text-[#327864]">{a.attributeName}</td>
                    <td className="max-w-[220px] truncate px-4 py-2.5 text-gray-500" title={a.beforeValue}>
                      {a.beforeValue || '—'}
                    </td>
                    <td className="max-w-[220px] truncate px-4 py-2.5 font-semibold text-[#1f1b24]" title={a.afterValue}>
                      {a.afterValue || '—'}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          ) : (
            <table className="min-w-full divide-y divide-gray-200 text-left text-xs">
              <thead className="bg-[#F8FAFC] text-[10.5px] font-bold uppercase tracking-wide text-gray-500">
                <tr>
                  <th className="px-4 py-3">Timestamp</th>
                  <th className="px-4 py-3">Employee</th>
                  <th className="px-4 py-3">Collection / Doc</th>
                  <th className="px-4 py-3">Operation & Trigger</th>
                  <th className="px-4 py-3">Patched Fields</th>
                  <th className="px-4 py-3">Read-Back</th>
                </tr>
              </thead>
              <tbody className="divide-y divide-gray-100">
                {filteredRecon.map((r) => (
                  <tr key={r.logId} className="hover:bg-[#F8FAFC]">
                    <td className="whitespace-nowrap px-4 py-2.5 text-[11px] text-gray-500">{fmtUtc(r.createdAtUtc)}</td>
                    <td className="px-4 py-2.5 font-mono text-[11px] font-semibold text-[#4C4256]">{r.employeeEmail}</td>
                    <td className="px-4 py-2.5">
                      <span className="rounded bg-[#4C4256]/10 px-1.5 py-0.5 font-mono text-[10.5px] font-bold text-[#4C4256]">
                        {r.collection}
                      </span>
                      <p className="mt-0.5 font-mono text-[10px] text-gray-400">{r.docId}</p>
                    </td>
                    <td className="px-4 py-2.5">
                      <p className="font-semibold text-[#1f1b24]">{r.operation}</p>
                      <p className="text-[10.5px] text-gray-500">{r.triggerSource}</p>
                    </td>
                    <td className="max-w-[300px] truncate px-4 py-2.5 font-mono text-[10.5px] text-gray-600" title={r.patchedAfterJson}>
                      {r.patchedAfterJson}
                    </td>
                    <td className="px-4 py-2.5">
                      {r.verifiedReadBack ? (
                        <span className="inline-flex items-center gap-1 rounded-full bg-emerald-50 px-2 py-0.5 text-[10.5px] font-bold text-emerald-700">
                          <CheckCircle2 className="h-3 w-3" /> Verified
                        </span>
                      ) : (
                        <span className="rounded-full bg-red-100 px-2 py-0.5 text-[10.5px] font-bold text-red-700">
                          Check
                        </span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </div>
      </div>

      {/* Employee Full SQL Record Slide-Over Drawer */}
      {selectedEmp && (
        <div className="fixed inset-0 z-50 flex justify-end bg-black/40 backdrop-blur-[1px]">
          <div className="flex h-full w-full max-w-2xl flex-col bg-white shadow-2xl">
            <div className="flex items-center justify-between border-b border-gray-200 bg-[#4C4256] px-5 py-4 text-white">
              <div>
                <h3 className="text-base font-bold">{selectedEmp.displayName || selectedEmp.email}</h3>
                <p className="font-mono text-xs text-white/80">
                  {selectedEmp.email} · {selectedEmp.lifecycleStatus}
                </p>
              </div>
              <button
                type="button"
                onClick={() => setSelectedEmp(null)}
                className="rounded-lg p-1.5 text-white/80 hover:bg-white/10 hover:text-white"
              >
                <X className="h-5 w-5" />
              </button>
            </div>

            <div className="flex-1 space-y-5 overflow-y-auto p-5 text-xs">
              {/* Side-by-side M365 & Non-M365 Cards */}
              <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
                <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3.5">
                  <p className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#327864]">
                    m365.EmployeeState
                  </p>
                  <dl className="space-y-1.5">
                    <div><dt className="text-gray-400">Title / Certs</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.title || '—'} {selectedEmp.licensesCerts ? `(${selectedEmp.licensesCerts})` : ''}</dd></div>
                    <div><dt className="text-gray-400">Department / Office</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.department || '—'} · {selectedEmp.officeLocation || '—'}</dd></div>
                    <div><dt className="text-gray-400">Supervisor</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.managerName || '—'}</dd></div>
                    <div><dt className="text-gray-400">License / MFA</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.licenseTier || '—'} · MFA: {selectedEmp.mfaEnabled || 'Yes'}</dd></div>
                    <div><dt className="text-gray-400">Teams Phone</dt><dd className="font-mono font-semibold text-[#1f1b24]">{selectedEmp.teamsPhoneNumber || '—'} ({selectedEmp.phoneSystems || 'Off'})</dd></div>
                  </dl>
                </div>

                <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3.5">
                  <p className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                    non_m365.EmployeeState (Private SQL + Assets)
                  </p>
                  <dl className="space-y-1.5">
                    <div><dt className="text-gray-400">PC Assigned / Start Date</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.pcAssigned || '—'} · {selectedEmp.startDate || '—'}</dd></div>
                    <div><dt className="text-gray-400">Office Fob / Keys</dt><dd className="font-semibold text-[#1f1b24]">Fob: {selectedEmp.officeFob || '—'} · Keys: {selectedEmp.officeKeys || '—'}</dd></div>
                    <div><dt className="text-gray-400">Computer / Remote WS</dt><dd className="font-semibold text-[#1f1b24]">PC: {selectedEmp.provideComputer || '—'} · Remote WS: {selectedEmp.provideRemoteWorkstation || '—'}</dd></div>
                    <div><dt className="text-gray-400">Other Equipment</dt><dd className="font-semibold text-[#1f1b24]">{selectedEmp.otherEquipment || '—'}</dd></div>
                    <div><dt className="text-gray-400">Personal Email (SQL Only)</dt><dd className="font-mono text-[#1f1b24]">{selectedEmp.personalEmail || '—'}</dd></div>
                    <div><dt className="text-gray-400">Shipping Address (SQL Only)</dt><dd className="text-[#1f1b24]">{selectedEmp.shippingAddress || '—'}</dd></div>
                    {selectedEmp.hrNotes && (
                      <div><dt className="text-gray-400">HR Notes</dt><dd className="whitespace-pre-wrap text-[#1f1b24]">{selectedEmp.hrNotes}</dd></div>
                    )}
                  </dl>
                </div>
              </div>

              {detailLoading ? (
                <p className="py-6 text-center text-gray-500">Loading Form Q&A, Drives & Sync History…</p>
              ) : detail ? (
                <>
                  {/* Live AD Drive Permissions */}
                  <div>
                    <h4 className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                      Verified Active Directory Network Drives ({detail.drivePermissions.length})
                    </h4>
                    {detail.drivePermissions.length > 0 ? (
                      <div className="flex flex-wrap gap-1.5">
                        {detail.drivePermissions.map((dp, idx) => (
                          <span
                            key={`${dp.adGroupName}-${idx}`}
                            className="inline-flex items-center gap-1 rounded-lg border border-[#327864]/30 bg-[#327864]/10 px-2.5 py-1 text-[11px] font-bold text-[#327864]"
                          >
                            <HardDrive className="h-3 w-3" />
                            {dp.driveLetter} {dp.driveLabel} ({dp.adGroupName})
                          </span>
                        ))}
                      </div>
                    ) : (
                      <p className="text-gray-400">Standard GPO mapped drives only (no restricted A:–Y: groups).</p>
                    )}
                  </div>

                  {/* Mobile Assets */}
                  {detail.mobileAssets.length > 0 && (
                    <div>
                      <h4 className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                        Assigned Mobile / Cellular Assets ({detail.mobileAssets.length})
                      </h4>
                      <div className="space-y-1.5">
                        {detail.mobileAssets.map((ma, i) => (
                          <div key={i} className="rounded-lg border border-gray-200 bg-gray-50 px-3 py-2 font-mono text-[11px]">
                            <strong>{ma.deviceType}</strong> · {ma.manufacturer} {ma.model} · Ph: {ma.phoneNumber || '—'} · IMEI: {ma.imei || '—'} · SIM: {ma.simNumber || '—'}
                          </div>
                        ))}
                      </div>
                    </div>
                  )}

                  {/* Non-M365 Questions */}
                  <div>
                    <h4 className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                      Non-M365 Form Q&A History ({detail.nonM365Questions.length})
                    </h4>
                    {detail.nonM365Questions.length > 0 ? (
                      <div className="max-h-52 overflow-y-auto rounded-xl border border-gray-200">
                        <table className="min-w-full divide-y divide-gray-100 text-[11px]">
                          <tbody className="divide-y divide-gray-100">
                            {detail.nonM365Questions.map((q, idx) => (
                              <tr key={idx}>
                                <td className="px-3 py-1.5 font-semibold text-[#4C4256]">{q.questionLabel}</td>
                                <td className="px-3 py-1.5 text-[#1f1b24]">{q.answerText}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    ) : (
                      <p className="text-gray-400">No historical Non-M365 intake questions recorded for this employee.</p>
                    )}
                  </div>

                  {/* M365 Questions */}
                  {detail.m365Questions.length > 0 && (
                    <div>
                      <h4 className="mb-2 text-[11px] font-bold uppercase tracking-wide text-[#327864]">
                        M365 Portal Q&A History ({detail.m365Questions.length})
                      </h4>
                      <div className="max-h-52 overflow-y-auto rounded-xl border border-gray-200">
                        <table className="min-w-full divide-y divide-gray-100 text-[11px]">
                          <tbody className="divide-y divide-gray-100">
                            {detail.m365Questions.map((q, idx) => (
                              <tr key={idx}>
                                <td className="px-3 py-1.5 font-semibold text-[#327864]">{q.questionLabel}</td>
                                <td className="px-3 py-1.5 text-[#1f1b24]">{q.answerText}</td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    </div>
                  )}
                </>
              ) : null}
            </div>
          </div>
        </div>
      )}
    </div>
  );
}