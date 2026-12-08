import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Award,
  Building2,
  Calendar,
  Check,
  CheckCircle2,
  CircleAlert,
  Clock,
  FlaskConical,
  LoaderCircle,
  Mail,
  Play,
  RefreshCw,
  Search,
  Send,
  Sparkles,
  UserCheck,
  Users,
  X,
} from 'lucide-react';
import { CERTIFICATION_ACRONYMS, type PortalRole, type PortalUser } from '../types/portal';

export interface LifecycleDirectoryUser {
  alias: string;
  samAccountName?: string;
  name: string;
  displayName?: string;
  givenName?: string;
  surname?: string;
  email: string;
  title?: string;
  department?: string;
  office?: string;
  fax?: string;
  managerName?: string;
  managerEmail?: string;
  hasVaultedPassword?: boolean;
  source?: string;
}

interface LifecycleJobStage {
  id: string;
  label: string;
  status: 'pending' | 'running' | 'completed' | 'error' | 'warning';
  detail: string;
}

interface LifecycleJobStatus {
  jobId: string;
  workflowType: string;
  isDryRun?: boolean;
  state: 'Running' | 'Completed' | 'Failed';
  percent: number;
  activeStage: number;
  employeeName: string;
  email: string;
  error?: string | null;
  verificationResults?: string[];
  stages: LifecycleJobStage[];
  logs: string[];
  transcriptTail?: string[];
}

interface ScheduledLifecycleJob {
  jobId: string;
  workflowType: string;
  action: string;
  employeeName: string;
  employeeAlias: string;
  employeeEmail: string;
  summary: string;
  effectiveDate?: string;
  scheduledForUtc: string;
  submittedByName?: string;
  status: string;
}

export interface ProfileChangeWorkspaceProps {
  currentUser: PortalUser;
  effectiveRole: PortalRole;
  directory: LifecycleDirectoryUser[];
  runMode: 'DryRun' | 'LiveWebhook';
  onCompleted?: () => void;
}

const CHANGE_TYPE_OPTIONS = [
  'Title Change',
  'Licenses / Certs',
  'Department Transfer',
  'Office Transfer',
  'Supervisor Transfer',
  'Signature Change',
  'First Name Change',
  'Last Name Change',
  'Other',
] as const;

const BATCH_CHANGE_TYPE_OPTIONS = [
  'Supervisor Transfer',
  'Department Transfer',
  'Office Transfer',
  'Title Change',
  'Other',
] as const;

const NICKNAME_GROUPS: string[][] = [
  ['andy', 'andrew', 'andres'],
  ['mike', 'michael'],
  ['bill', 'billy', 'will', 'william'],
  ['bob', 'bobby', 'rob', 'robert'],
  ['jim', 'jimmy', 'james'],
  ['chris', 'christopher'],
  ['dan', 'danny', 'daniel'],
  ['dave', 'david'],
  ['matt', 'matthew'],
  ['nick', 'nicholas'],
  ['steve', 'steven', 'stephen'],
  ['tom', 'tommy', 'thomas'],
  ['tony', 'anthony'],
  ['alex', 'alexander', 'alexandra'],
  ['ben', 'benjamin'],
  ['ed', 'eddie', 'edward'],
  ['greg', 'gregory'],
  ['jeff', 'jeffrey'],
  ['joe', 'joey', 'joseph'],
  ['josh', 'joshua'],
  ['ken', 'kenny', 'kenneth'],
  ['sam', 'samuel', 'samantha'],
  ['tim', 'timothy'],
  ['liz', 'beth', 'elizabeth'],
  ['kate', 'katie', 'kaitlyn', 'katherine', 'catherine'],
  ['jen', 'jenny', 'jennifer'],
  ['steph', 'stephanie'],
  ['cj', 'c.j.'],
];

function normalizePersonToken(s: string): string {
  return s
    .toLowerCase()
    .replace(/,.*$/, '')
    .replace(/[^a-z0-9\s]/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function areFirstNamesCompatible(a: string, b: string): boolean {
  if (!a || !b) return false;
  if (a === b) return true;
  if (a.length >= 3 && b.startsWith(a)) return true;
  if (b.length >= 3 && a.startsWith(b)) return true;
  return NICKNAME_GROUPS.some((grp) => grp.includes(a) && grp.includes(b));
}

function matchPastedNamesToDirectory(
  rawText: string,
  directory: LifecycleDirectoryUser[],
): { matched: LifecycleDirectoryUser[]; unmatched: string[] } {
  const rawLines = rawText
    .split(/\r?\n|;/)
    .map((line) =>
      line
        .replace(/^\s*[-*•–—]+\s*/, '')
        .replace(/^\s*\d+[.)]\s*/, '')
        .trim(),
    )
    .filter(Boolean);

  const matched: LifecycleDirectoryUser[] = [];
  const seenAliases = new Set<string>();
  const unmatched: string[] = [];

  for (const line of rawLines) {
    const low = line.toLowerCase();
    const norm = normalizePersonToken(line);
    if (!norm) continue;

    // 1. Exact email, alias, or normalized full name
    let hit = directory.find(
      (u) =>
        u.email.toLowerCase() === low ||
        u.alias.toLowerCase() === low ||
        normalizePersonToken(u.displayName || u.name) === norm,
    );

    // 2. First + Last with nickname / prefix support (unambiguous match only)
    if (!hit) {
      const parts = norm.split(' ').filter(Boolean);
      if (parts.length >= 2) {
        const first = parts[0];
        const last = parts[parts.length - 1];
        const candidates = directory.filter((u) => {
          const uNorm = normalizePersonToken(u.displayName || u.name);
          const uParts = uNorm.split(' ').filter(Boolean);
          if (uParts.length < 2) return false;
          const uFirst = uParts[0];
          const uLast = uParts[uParts.length - 1];
          return uLast === last && areFirstNamesCompatible(first, uFirst);
        });
        if (candidates.length === 1) {
          hit = candidates[0];
        }
      }
    }

    if (hit) {
      if (!seenAliases.has(hit.alias.toLowerCase())) {
        seenAliases.add(hit.alias.toLowerCase());
        matched.push(hit);
      }
    } else {
      unmatched.push(line);
    }
  }

  return { matched, unmatched };
}

const PROFILE_DEPARTMENTS = [
  'CEI',
  'Civil',
  'Corporate',
  'Finance',
  'HR',
  'IT',
  'Landscape',
  'Marketing FDOT',
  'Marketing P2',
  'Operations',
  'Planning',
  'Project Control',
  'SUE',
  'Survey',
  'Transportation',
  'Utility Coordination',
  'Other',
] as const;

const PROFILE_OFFICES = [
  'Pompano Beach',
  'Miami',
  'Orlando',
  'Port St. Lucie',
  'West Palm Beach',
  'Remote',
  'Other',
] as const;

function getTeamsLisPreview(office: string): string {
  switch (office.trim().toLowerCase()) {
    case 'pompano beach':
    case 'corporate office':
      return 'Keith Pompano';
    case 'miami':
      return 'Miami Office';
    case 'orlando':
      return 'Orlando Office';
    case 'west palm beach':
    case 'west palm':
      return 'West Palm Beach Office';
    case 'port st. lucie':
    case 'port saint lucie':
      return 'Port Saint Lucie Office';
    case 'remote':
      return 'Remote';
    default:
      return 'Custom / Manual E911 Review';
  }
}

function normalizeOfficeChoice(raw?: string): string {
  const v = (raw || '').trim().toLowerCase();
  if (v === 'corporate office' || v === 'pompano beach') return 'Pompano Beach';
  if (v === 'west palm' || v === 'west palm beach') return 'West Palm Beach';
  if (v === 'port saint lucie' || v === 'port st. lucie') return 'Port St. Lucie';
  if (v === 'miami') return 'Miami';
  if (v === 'orlando') return 'Orlando';
  if (v === 'remote') return 'Remote';
  return raw ? raw.trim() : '';
}

function parseCertString(raw?: string): { standard: string[]; custom: string } {
  if (!raw || !raw.trim()) return { standard: [], custom: '' };
  const stdSet = new Set<string>(CERTIFICATION_ACRONYMS);
  const parts = raw
    .split(',')
    .map((p) => p.trim())
    .filter(Boolean);
  const standard: string[] = [];
  const other: string[] = [];
  for (const p of parts) {
    const upper = p.toUpperCase();
    if (stdSet.has(upper)) {
      if (!standard.includes(upper)) standard.push(upper);
    } else {
      other.push(p);
    }
  }
  return { standard, custom: other.join(', ') };
}

function buildCertString(standard: string[], custom: string): string {
  const tokens: string[] = [...standard];
  for (const piece of custom
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean)) {
    if (!tokens.some((t) => t.toLowerCase() === piece.toLowerCase())) {
      tokens.push(piece);
    }
  }
  return tokens.join(', ');
}

function splitDisplayName(user: LifecycleDirectoryUser): { first: string; last: string } {
  if (user.givenName || user.surname) {
    return { first: user.givenName || '', last: user.surname || '' };
  }
  const parts = (user.displayName || user.name || '').trim().split(/\s+/);
  return {
    first: parts[0] || '',
    last: parts.slice(1).join(' '),
  };
}

export default function ProfileChangeWorkspace({
  currentUser,
  effectiveRole,
  directory,
  runMode,
  onCompleted,
}: ProfileChangeWorkspaceProps) {
  const isDryRun = effectiveRole === 'IT' && runMode === 'DryRun';
  const todayIso = useMemo(() => new Date().toISOString().slice(0, 10), []);

  // Mode & Employee selection (Single vs. Group / Batch)
  const [updateMode, setUpdateMode] = useState<'single' | 'batch'>('single');
  const [empQuery, setEmpQuery] = useState('');
  const [empDropdownOpen, setEmpDropdownOpen] = useState(false);
  const [selectedEmp, setSelectedEmp] = useState<LifecycleDirectoryUser | null>(null);
  const [batchEmployees, setBatchEmployees] = useState<LifecycleDirectoryUser[]>([]);
  const [pasteBoxOpen, setPasteBoxOpen] = useState(false);
  const [pasteText, setPasteText] = useState('');
  const [unmatchedPasted, setUnmatchedPasted] = useState<string[]>([]);

  // Change types & timing
  const [changeTypes, setChangeTypes] = useState<string[]>([]);
  const [effectiveDate, setEffectiveDate] = useState(todayIso);
  const [executionMode, setExecutionMode] = useState<'Immediate' | 'Scheduled'>('Immediate');
  const [scheduledTime, setScheduledTime] = useState('06:00');

  // Attribute inputs
  const [newTitle, setNewTitle] = useState('');
  const [selectedCerts, setSelectedCerts] = useState<string[]>([]);
  const [customCerts, setCustomCerts] = useState('');
  const [newDept, setNewDept] = useState('');
  const [newDeptOther, setNewDeptOther] = useState('');
  const [newOffice, setNewOffice] = useState('');
  const [newOfficeOther, setNewOfficeOther] = useState('');
  const [supQuery, setSupQuery] = useState('');
  const [supDropdownOpen, setSupDropdownOpen] = useState(false);
  const [selectedSup, setSelectedSup] = useState<LifecycleDirectoryUser | null>(null);
  const [signatureNotes, setSignatureNotes] = useState('');
  const [newFirstName, setNewFirstName] = useState('');
  const [newLastName, setNewLastName] = useState('');
  const [otherNotes, setOtherNotes] = useState('');

  // Execution & polling state
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [scheduledBanner, setScheduledBanner] = useState<string | null>(null);
  const [activeJob, setActiveJob] = useState<LifecycleJobStatus | null>(null);
  const [elapsedSec, setElapsedSec] = useState(0);
  const pollRef = useRef<number | null>(null);
  const tickRef = useRef<number | null>(null);

  // Scheduled queue
  const [scheduledJobs, setScheduledJobs] = useState<ScheduledLifecycleJob[]>([]);
  const [loadingScheduled, setLoadingScheduled] = useState(false);

  const authHeaders = useMemo(
    () => ({
      'Content-Type': 'application/json',
      'x-keith-user-email': currentUser.email,
      'x-keith-user-role': effectiveRole,
    }),
    [currentUser.email, effectiveRole],
  );

  const loadScheduledJobs = useCallback(async () => {
    setLoadingScheduled(true);
    try {
      const resp = await fetch('/api/lifecycle/scheduled', { headers: authHeaders });
      if (resp.ok) {
        const data = (await resp.json()) as { ok?: boolean; jobs?: ScheduledLifecycleJob[] };
        if (data.ok && Array.isArray(data.jobs)) {
          setScheduledJobs(
            data.jobs.filter((j) => j.workflowType === 'ProfileChange' && j.status === 'Scheduled'),
          );
        }
      }
    } catch {
      // Ignore network errors while offline
    } finally {
      setLoadingScheduled(false);
    }
  }, [authHeaders]);

  useEffect(() => {
    void loadScheduledJobs();
  }, [loadScheduledJobs]);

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
              if (data.job.state === 'Completed') {
                onCompleted?.();
                void loadScheduledJobs();
              }
            }
          }
        } catch {
          // Retry on next tick
        }
      };

      void pollOnce();
      pollRef.current = window.setInterval(() => void pollOnce(), 2000);
    },
    [authHeaders, loadScheduledJobs, onCompleted, stopPolling],
  );

  const handleSelectEmployee = (u: LifecycleDirectoryUser) => {
    setSelectedEmp(u);
    setEmpQuery(`${u.displayName || u.name} (${u.email})`);
    setEmpDropdownOpen(false);
    setSubmitError(null);
    setScheduledBanner(null);

    const parsedCerts = parseCertString(u.fax);
    const splitName = splitDisplayName(u);
    setNewTitle(u.title || '');
    setSelectedCerts(parsedCerts.standard);
    setCustomCerts(parsedCerts.custom);
    setNewDept(u.department || '');
    setNewDeptOther('');
    setNewOffice(normalizeOfficeChoice(u.office));
    setNewOfficeOther('');
    setSelectedSup(null);
    setSupQuery('');
    setSignatureNotes('');
    setNewFirstName(splitName.first);
    setNewLastName(splitName.last);
    setOtherNotes('');
  };

  const toggleChangeType = (typeName: string) => {
    setChangeTypes((prev) =>
      prev.includes(typeName) ? prev.filter((x) => x !== typeName) : [...prev, typeName],
    );
  };

  const toggleCert = (acr: string) => {
    setSelectedCerts((prev) =>
      prev.includes(acr) ? prev.filter((c) => c !== acr) : [...prev, acr],
    );
  };

  const filteredEmployees = useMemo(() => {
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

  const handleSwitchUpdateMode = (nextMode: 'single' | 'batch') => {
    if (nextMode === updateMode) return;
    setUpdateMode(nextMode);
    setSubmitError(null);
    setScheduledBanner(null);
    setUnmatchedPasted([]);
    setEmpDropdownOpen(false);
    if (nextMode === 'batch') {
      setChangeTypes((prev) =>
        prev.filter((t) => (BATCH_CHANGE_TYPE_OPTIONS as readonly string[]).includes(t)),
      );
      if (selectedEmp && batchEmployees.length === 0) {
        setBatchEmployees([selectedEmp]);
      }
      setEmpQuery('');
    } else {
      if (!selectedEmp && batchEmployees.length > 0) {
        handleSelectEmployee(batchEmployees[0]);
      }
    }
  };

  const addBatchEmployee = (u: LifecycleDirectoryUser) => {
    setBatchEmployees((prev) =>
      prev.some((x) => x.alias.toLowerCase() === u.alias.toLowerCase()) ? prev : [...prev, u],
    );
    setEmpQuery('');
  };

  const removeBatchEmployee = (alias: string) => {
    setBatchEmployees((prev) => prev.filter((x) => x.alias.toLowerCase() !== alias.toLowerCase()));
  };

  const handleMatchPastedNames = () => {
    if (!pasteText.trim()) return;
    const { matched, unmatched } = matchPastedNamesToDirectory(pasteText, directory);
    if (matched.length > 0) {
      setBatchEmployees((prev) => {
        const next = [...prev];
        for (const m of matched) {
          if (!next.some((x) => x.alias.toLowerCase() === m.alias.toLowerCase())) {
            next.push(m);
          }
        }
        return next;
      });
    }
    setUnmatchedPasted(unmatched);
    if (unmatched.length === 0) {
      setPasteText('');
      setPasteBoxOpen(false);
    }
  };

  const batchAliasSet = useMemo(
    () => new Set(batchEmployees.map((u) => u.alias.toLowerCase())),
    [batchEmployees],
  );

  const hasTargetSelection = updateMode === 'batch' ? batchEmployees.length > 0 : Boolean(selectedEmp);

  const filteredSupervisors = useMemo(() => {
    const q = supQuery.trim().toLowerCase();
    const pool = directory.filter((u) => {
      if (updateMode === 'single') return !selectedEmp || u.alias !== selectedEmp.alias;
      return true;
    });
    if (!q) return pool.slice(0, 15);
    return pool
      .filter(
        (u) =>
          (u.displayName || u.name).toLowerCase().includes(q) ||
          u.email.toLowerCase().includes(q) ||
          (u.title || '').toLowerCase().includes(q),
      )
      .slice(0, 15);
  }, [directory, selectedEmp, supQuery]);

  const resolvedCerts = useMemo(
    () => buildCertString(selectedCerts, customCerts),
    [selectedCerts, customCerts],
  );
  const resolvedDept = newDept === 'Other' ? newDeptOther.trim() : newDept;
  const resolvedOffice = newOffice === 'Other' ? newOfficeOther.trim() : newOffice;

  // Build live Before -> After preview rows
  const previewDiffs = useMemo(() => {
    if (!selectedEmp) return [];
    const rows: Array<{ field: string; before: string; after: string }> = [];
    const splitName = splitDisplayName(selectedEmp);

    if (changeTypes.includes('Title Change') && newTitle.trim()) {
      rows.push({
        field: 'Job Title',
        before: selectedEmp.title || '(Blank)',
        after: newTitle.trim(),
      });
    }
    if (changeTypes.includes('Licenses / Certs') || changeTypes.includes('Signature Change')) {
      if (resolvedCerts !== (selectedEmp.fax || '').trim()) {
        rows.push({
          field: 'Licenses / Certs (AD Fax)',
          before: selectedEmp.fax || '(None)',
          after: resolvedCerts || '(Cleared)',
        });
      }
    }
    if (changeTypes.includes('Department Transfer') && resolvedDept) {
      rows.push({
        field: 'Department',
        before: selectedEmp.department || '(Blank)',
        after: resolvedDept,
      });
    }
    if (changeTypes.includes('Office Transfer') && resolvedOffice) {
      rows.push({
        field: 'Office & Teams E911',
        before: selectedEmp.office || '(Blank)',
        after: `${resolvedOffice} (E911: ${getTeamsLisPreview(resolvedOffice)})`,
      });
    }
    if (changeTypes.includes('Supervisor Transfer') && selectedSup) {
      rows.push({
        field: 'Supervisor (Manager)',
        before: selectedEmp.managerName || '(Not Set)',
        after: `${selectedSup.displayName || selectedSup.name} (${selectedSup.email})`,
      });
    }
    if (changeTypes.includes('First Name Change') && newFirstName.trim()) {
      rows.push({
        field: 'First Name',
        before: splitName.first || '(Blank)',
        after: newFirstName.trim(),
      });
    }
    if (changeTypes.includes('Last Name Change') && newLastName.trim()) {
      rows.push({
        field: 'Last Name',
        before: splitName.last || '(Blank)',
        after: newLastName.trim(),
      });
    }
    if (changeTypes.includes('Signature Change') && signatureNotes.trim()) {
      rows.push({
        field: 'Signature Note',
        before: '-',
        after: signatureNotes.trim(),
      });
    }
    if (changeTypes.includes('Other') && otherNotes.trim()) {
      rows.push({
        field: 'Other Change Note',
        before: '-',
        after: otherNotes.trim(),
      });
    }
    return rows;
  }, [
    selectedEmp,
    changeTypes,
    newTitle,
    resolvedCerts,
    resolvedDept,
    resolvedOffice,
    selectedSup,
    newFirstName,
    newLastName,
    signatureNotes,
    otherNotes,
  ]);

  const previewSigName = useMemo(() => {
    if (!selectedEmp) return '';
    const splitName = splitDisplayName(selectedEmp);
    const fn = changeTypes.includes('First Name Change') && newFirstName.trim() ? newFirstName.trim() : splitName.first;
    const ln = changeTypes.includes('Last Name Change') && newLastName.trim() ? newLastName.trim() : splitName.last;
    const base = `${fn} ${ln}`.trim() || selectedEmp.displayName || selectedEmp.name;
    const activeFax =
      changeTypes.includes('Licenses / Certs') || changeTypes.includes('Signature Change')
        ? resolvedCerts
        : (selectedEmp.fax || '').trim();
    return activeFax ? `${base}, ${activeFax}` : base;
  }, [selectedEmp, changeTypes, newFirstName, newLastName, resolvedCerts]);

  const previewSigTitle =
    changeTypes.includes('Title Change') && newTitle.trim()
      ? newTitle.trim()
      : selectedEmp?.title || 'Staff';
  const previewSigDept =
    changeTypes.includes('Department Transfer') && resolvedDept
      ? resolvedDept
      : selectedEmp?.department || 'KEITH';
  const previewSigOffice =
    changeTypes.includes('Office Transfer') && resolvedOffice
      ? resolvedOffice
      : selectedEmp?.office || 'Pompano Beach';

  const batchPreviewEntries = useMemo(() => {
    if (updateMode !== 'batch' || batchEmployees.length === 0) return [];
    return batchEmployees.map((emp) => {
      const rows: Array<{ field: string; before: string; after: string }> = [];
      let selfSupWarning = false;

      if (changeTypes.includes('Supervisor Transfer') && selectedSup) {
        if (emp.email.toLowerCase() === selectedSup.email.toLowerCase()) {
          selfSupWarning = true;
        } else if ((emp.managerEmail || '').toLowerCase() !== selectedSup.email.toLowerCase()) {
          rows.push({
            field: 'Supervisor',
            before: emp.managerName || '(Not Set)',
            after: selectedSup.displayName || selectedSup.name,
          });
        }
      }
      if (changeTypes.includes('Department Transfer') && resolvedDept) {
        if ((emp.department || '').trim().toLowerCase() !== resolvedDept.trim().toLowerCase()) {
          rows.push({
            field: 'Department',
            before: emp.department || '(Blank)',
            after: resolvedDept,
          });
        }
      }
      if (changeTypes.includes('Office Transfer') && resolvedOffice) {
        if (normalizeOfficeChoice(emp.office).toLowerCase() !== resolvedOffice.trim().toLowerCase()) {
          rows.push({
            field: 'Office & E911',
            before: emp.office || '(Blank)',
            after: resolvedOffice,
          });
        }
      }
      if (changeTypes.includes('Title Change') && newTitle.trim()) {
        if ((emp.title || '').trim() !== newTitle.trim()) {
          rows.push({
            field: 'Title',
            before: emp.title || '(Blank)',
            after: newTitle.trim(),
          });
        }
      }
      if (changeTypes.includes('Other') && otherNotes.trim()) {
        rows.push({
          field: 'Note',
          before: '-',
          after: otherNotes.trim(),
        });
      }

      return { emp, rows, selfSupWarning };
    });
  }, [
    updateMode,
    batchEmployees,
    changeTypes,
    selectedSup,
    resolvedDept,
    resolvedOffice,
    newTitle,
    otherNotes,
  ]);

  const batchActionableEmployees = useMemo(
    () => batchPreviewEntries.filter((e) => e.rows.length > 0).map((e) => e.emp),
    [batchPreviewEntries],
  );

  const canSubmit =
    updateMode === 'batch'
      ? Boolean(batchActionableEmployees.length > 0 && !submitting)
      : Boolean(selectedEmp && previewDiffs.length > 0 && !submitting);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (updateMode === 'batch') {
      if (batchActionableEmployees.length === 0) return;
    } else if (!selectedEmp || previewDiffs.length === 0) {
      return;
    }

    setSubmitting(true);
    setSubmitError(null);
    setScheduledBanner(null);

    const changesPayload: Record<string, string> = {};
    if (changeTypes.includes('Title Change') && newTitle.trim()) {
      changesPayload.title = newTitle.trim();
    }
    if (
      updateMode === 'single' &&
      (changeTypes.includes('Licenses / Certs') || changeTypes.includes('Signature Change'))
    ) {
      changesPayload.fax = resolvedCerts;
    }
    if (changeTypes.includes('Department Transfer') && resolvedDept) {
      changesPayload.department = resolvedDept;
    }
    if (changeTypes.includes('Office Transfer') && resolvedOffice) {
      changesPayload.office = resolvedOffice;
    }
    if (changeTypes.includes('Supervisor Transfer') && selectedSup) {
      changesPayload.supervisorEmail = selectedSup.email;
    }
    if (updateMode === 'single' && changeTypes.includes('First Name Change') && newFirstName.trim()) {
      changesPayload.firstName = newFirstName.trim();
    }
    if (updateMode === 'single' && changeTypes.includes('Last Name Change') && newLastName.trim()) {
      changesPayload.lastName = newLastName.trim();
    }
    const combinedNotes = [
      updateMode === 'single' ? signatureNotes.trim() : '',
      otherNotes.trim(),
    ]
      .filter(Boolean)
      .join(' | ');
    if (combinedNotes) {
      changesPayload.signatureNotes = combinedNotes;
    }

    let scheduledForUtc = '';
    if (!isDryRun && executionMode === 'Scheduled') {
      const localDt = new Date(`${effectiveDate}T${scheduledTime || '06:00'}:00`);
      if (Number.isNaN(localDt.getTime())) {
        setSubmitError('Please select a valid scheduled effective date and time.');
        setSubmitting(false);
        return;
      }
      scheduledForUtc = localDt.toISOString();
    }

    const batchSummaryLabel =
      updateMode === 'batch'
        ? `Group Update (${batchActionableEmployees.length} Employees)`
        : selectedEmp!.displayName || selectedEmp!.name;

    try {
      const resp = await fetch('/api/profile-change/submit', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify(
          updateMode === 'batch'
            ? {
                batchMode: true,
                employees: batchActionableEmployees.map((u) => ({
                  name: u.displayName || u.name,
                  alias: u.alias,
                  email: u.email,
                })),
                employeeName: batchSummaryLabel,
                employeeAlias: `batch-${batchActionableEmployees.length}`,
                employeeEmail: `${batchActionableEmployees.length} employees`,
                effectiveDate,
                executionMode: isDryRun ? 'Immediate' : executionMode,
                scheduledForUtc,
                changeTypes,
                changes: changesPayload,
                isDryRun,
                submittedByName: currentUser.displayName,
                submittedByEmail: currentUser.email,
              }
            : {
                employeeName: selectedEmp!.displayName || selectedEmp!.name,
                employeeAlias: selectedEmp!.alias,
                employeeEmail: selectedEmp!.email,
                effectiveDate,
                executionMode: isDryRun ? 'Immediate' : executionMode,
                scheduledForUtc,
                changeTypes,
                changes: changesPayload,
                isDryRun,
                submittedByName: currentUser.displayName,
                submittedByEmail: currentUser.email,
              },
        ),
      });
      const data = (await resp.json()) as {
        ok?: boolean;
        scheduled?: boolean;
        dispatched?: boolean;
        jobId?: string;
        error?: string;
      };
      if (!resp.ok || !data.ok) {
        throw new Error(data.error || `Request failed (HTTP ${resp.status})`);
      }

      if (data.scheduled && data.jobId) {
        setScheduledBanner(
          `Scheduled automated profile change ${data.jobId} for ${batchSummaryLabel} on ${effectiveDate} at ${scheduledTime}.`,
        );
        void loadScheduledJobs();
      } else if (data.jobId) {
        startPollingJob(data.jobId);
      }
    } catch (err) {
      setSubmitError(err instanceof Error ? err.message : 'Unable to submit profile change.');
    } finally {
      setSubmitting(false);
    }
  };

  const handleRunScheduledNow = async (jobId: string) => {
    setSubmitError(null);
    try {
      const resp = await fetch('/api/profile-change/run-now', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({ jobId }),
      });
      const data = (await resp.json()) as { ok?: boolean; error?: string };
      if (!resp.ok || !data.ok) throw new Error(data.error || 'Could not dispatch scheduled job.');
      void loadScheduledJobs();
      startPollingJob(jobId);
    } catch (err) {
      setSubmitError(err instanceof Error ? err.message : 'Failed to run scheduled change.');
    }
  };

  const handleCancelScheduled = async (jobId: string) => {
    try {
      await fetch('/api/lifecycle/cancel-scheduled', {
        method: 'POST',
        headers: authHeaders,
        body: JSON.stringify({ jobId }),
      });
      void loadScheduledJobs();
    } catch {
      // Ignore
    }
  };

  return (
    <div className="mx-auto max-w-[1440px] space-y-6 px-6 py-6">
      {/* Header Banner */}
      <div className="flex flex-wrap items-center justify-between gap-4 rounded-2xl border border-gray-200 bg-white px-6 py-5 shadow-2xs">
        <div className="flex items-start gap-3.5">
          <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-[#327864]/12 text-[#327864]">
            <UserCheck className="h-5 w-5" />
          </div>
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <h2 className="text-lg font-bold text-[#4C4256]">
                Automated Employee Profile & Status Change
              </h2>
              {isDryRun && (
                <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2.5 py-0.5 text-xs font-bold text-[#536E83]">
                  <FlaskConical className="h-3.5 w-3.5" /> Dry-Run Simulation Mode
                </span>
              )}
            </div>
            <p className="mt-0.5 text-sm text-gray-500">
              Updates Active Directory, syncs & verifies Microsoft 365, updates Teams E911 office locations,
              and automatically notifies <span className="font-semibold text-[#4C4256]">IT@keithteam.com</span> & Teams.
            </p>
          </div>
        </div>
        <button
          type="button"
          onClick={() => void loadScheduledJobs()}
          className="inline-flex items-center gap-1.5 rounded-lg border border-gray-200 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
        >
          <RefreshCw className={`h-3.5 w-3.5 ${loadingScheduled ? 'animate-spin' : ''}`} />
          Refresh Queue ({scheduledJobs.length})
        </button>
      </div>

      {/* Main 2-Column Layout */}
      <div className="grid grid-cols-1 gap-6 lg:grid-cols-12">
        {/* LEFT COLUMN: Smart HR/IT Change Form */}
        <form onSubmit={handleSubmit} className="space-y-5 lg:col-span-7">
          {/* Card 1: Employee & Effective Date */}
          <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
            <div className="mb-4 flex flex-wrap items-center justify-between gap-2">
              <div className="flex items-center gap-2 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                <Users className="h-4 w-4 text-[#327864]" />
                {updateMode === 'batch'
                  ? '1. Select Employees — Group / Batch Update'
                  : '1. Select Employee (Live M365 & AD Directory)'}
              </div>

              <div className="inline-flex rounded-xl border border-gray-200 bg-[#F8FAFC] p-0.5 text-xs font-bold">
                <button
                  type="button"
                  onClick={() => handleSwitchUpdateMode('single')}
                  className={`rounded-lg px-3 py-1 transition ${
                    updateMode === 'single'
                      ? 'bg-[#4C4256] text-white shadow-2xs'
                      : 'text-[#4C4256] hover:bg-white'
                  }`}
                >
                  Single Employee
                </button>
                <button
                  type="button"
                  onClick={() => handleSwitchUpdateMode('batch')}
                  className={`inline-flex items-center gap-1 rounded-lg px-3 py-1 transition ${
                    updateMode === 'batch'
                      ? 'bg-[#327864] text-white shadow-2xs'
                      : 'text-[#4C4256] hover:bg-white'
                  }`}
                >
                  <Users className="h-3.5 w-3.5" />
                  Group / Batch
                  {batchEmployees.length > 0 && (
                    <span className="ml-0.5 rounded-full bg-white/25 px-1.5 py-0.2 text-[10px]">
                      {batchEmployees.length}
                    </span>
                  )}
                </button>
              </div>
            </div>

            {updateMode === 'batch' && (
              <div className="mb-3 flex flex-wrap items-center justify-between gap-2 rounded-xl border border-[#327864]/20 bg-[#327864]/5 px-3.5 py-2 text-xs text-[#4C4256]">
                <span>
                  Apply one shared supervisor, department, office, or title change to multiple employees in a{' '}
                  <strong>single Entra Delta Sync</strong>.
                </span>
                <button
                  type="button"
                  onClick={() => setPasteBoxOpen((o) => !o)}
                  className="shrink-0 rounded-lg border border-[#327864] bg-white px-2.5 py-1 text-xs font-bold text-[#327864] hover:bg-[#327864] hover:text-white transition"
                >
                  {pasteBoxOpen ? 'Hide Paste Box' : 'Paste Names from Email'}
                </button>
              </div>
            )}

            {updateMode === 'batch' && pasteBoxOpen && (
              <div className="mb-3 space-y-2 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
                <label className="block text-xs font-bold text-[#4C4256]">
                  Paste bulleted or newline-separated employee names (e.g. from HR email):
                </label>
                <textarea
                  rows={4}
                  value={pasteText}
                  onChange={(e) => setPasteText(e.target.value)}
                  placeholder={'- Andrew Hunter\n- Andy Perez\n- Mike Sotiriou\n- CJ Smith'}
                  className="w-full rounded-lg border border-gray-300 bg-white p-2.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[11px] text-gray-500">
                    Auto-strips bullets & matches common nicknames against live KEITH directory.
                  </span>
                  <button
                    type="button"
                    onClick={handleMatchPastedNames}
                    disabled={!pasteText.trim()}
                    className="rounded-lg bg-[#327864] px-3 py-1.5 text-xs font-bold text-white hover:bg-[#276050] disabled:opacity-45"
                  >
                    Match & Add Employees
                  </button>
                </div>
              </div>
            )}

            {updateMode === 'batch' && unmatchedPasted.length > 0 && (
              <div className="mb-3 flex items-start justify-between gap-2 rounded-xl border border-amber-300 bg-amber-50 px-3.5 py-2.5 text-xs text-amber-900">
                <div>
                  <span className="font-bold">Could not auto-match ({unmatchedPasted.length}): </span>
                  <span>{unmatchedPasted.join(', ')}</span>
                  <div className="mt-0.5 text-[11px] text-amber-800">
                    Search and add these manually below if needed.
                  </div>
                </div>
                <button
                  type="button"
                  onClick={() => setUnmatchedPasted([])}
                  className="text-amber-700 hover:text-amber-950"
                >
                  <X className="h-3.5 w-3.5" />
                </button>
              </div>
            )}

            <div className="relative">
              <Search className="pointer-events-none absolute left-3 top-2.5 h-4 w-4 text-gray-400" />
              <input
                type="text"
                value={empQuery}
                onFocus={() => setEmpDropdownOpen(true)}
                onChange={(e) => {
                  setEmpQuery(e.target.value);
                  setEmpDropdownOpen(true);
                }}
                placeholder={
                  updateMode === 'batch'
                    ? 'Search and click employees to add to this batch...'
                    : 'Search KEITH employee by name, email, or department...'
                }
                className="w-full rounded-xl border border-gray-300 bg-white py-2 pl-9 pr-9 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
              />
              {empQuery && (
                <button
                  type="button"
                  onClick={() => {
                    setEmpQuery('');
                    if (updateMode === 'single') {
                      setSelectedEmp(null);
                      setChangeTypes([]);
                    }
                  }}
                  className="absolute right-2.5 top-2.5 text-gray-400 hover:text-gray-600"
                >
                  <X className="h-4 w-4" />
                </button>
              )}

              {empDropdownOpen && filteredEmployees.length > 0 && (
                <div className="absolute z-20 mt-1 max-h-64 w-full overflow-y-auto rounded-xl border border-gray-200 bg-white py-1 shadow-lg">
                  {filteredEmployees.map((u) => {
                    const alreadyInBatch =
                      updateMode === 'batch' && batchAliasSet.has(u.alias.toLowerCase());
                    return (
                      <button
                        key={u.alias}
                        type="button"
                        onClick={() => {
                          if (updateMode === 'batch') {
                            if (alreadyInBatch) {
                              removeBatchEmployee(u.alias);
                            } else {
                              addBatchEmployee(u);
                            }
                          } else {
                            handleSelectEmployee(u);
                          }
                        }}
                        className={`flex w-full items-center justify-between px-3.5 py-2 text-left text-sm hover:bg-[#327864]/8 ${
                          alreadyInBatch ? 'bg-[#327864]/6' : ''
                        }`}
                      >
                        <div>
                          <div className="flex items-center gap-1.5 font-semibold text-[#4C4256]">
                            {u.displayName || u.name}
                            {alreadyInBatch && (
                              <span className="inline-flex items-center gap-0.5 rounded bg-[#327864] px-1.5 py-0.5 text-[10px] font-bold text-white">
                                <Check className="h-2.5 w-2.5" /> Selected
                              </span>
                            )}
                            {u.fax && (
                              <span className="rounded bg-[#A0DDCF]/45 px-1.5 py-0.5 text-[10px] font-bold text-[#327864]">
                                {u.fax}
                              </span>
                            )}
                          </div>
                          <div className="text-xs text-gray-500">
                            {u.title || 'Staff'} · {u.department || 'KEITH'}
                            {u.office ? ` · ${u.office}` : ''}
                            {u.managerName ? ` · Sup: ${u.managerName}` : ''}
                          </div>
                        </div>
                        <span className="font-mono text-xs text-gray-400">{u.email}</span>
                      </button>
                    );
                  })}
                  {updateMode === 'batch' && (
                    <div className="sticky bottom-0 border-t border-gray-100 bg-gray-50 px-3 py-1.5 text-right">
                      <button
                        type="button"
                        onClick={() => setEmpDropdownOpen(false)}
                        className="text-xs font-bold text-[#327864] hover:underline"
                      >
                        Done Selecting ({batchEmployees.length})
                      </button>
                    </div>
                  )}
                </div>
              )}
            </div>

            {updateMode === 'single' && selectedEmp && (
              <div className="mt-4 grid grid-cols-2 gap-3 rounded-xl border border-[#327864]/20 bg-[#F8FAFC] p-3.5 text-xs sm:grid-cols-3">
                <div>
                  <span className="font-semibold text-gray-400">Current Title</span>
                  <div className="mt-0.5 font-semibold text-[#4C4256]">{selectedEmp.title || '—'}</div>
                </div>
                <div>
                  <span className="font-semibold text-gray-400">Department</span>
                  <div className="mt-0.5 font-semibold text-[#4C4256]">{selectedEmp.department || '—'}</div>
                </div>
                <div>
                  <span className="font-semibold text-gray-400">Office Location</span>
                  <div className="mt-0.5 font-semibold text-[#4C4256]">{selectedEmp.office || '—'}</div>
                </div>
                <div>
                  <span className="font-semibold text-gray-400">Licenses / Certs (Fax)</span>
                  <div className="mt-0.5 font-semibold text-[#327864]">{selectedEmp.fax || '(None)'}</div>
                </div>
                <div className="col-span-2">
                  <span className="font-semibold text-gray-400">Current Supervisor</span>
                  <div className="mt-0.5 font-semibold text-[#4C4256]">
                    {selectedEmp.managerName || '(Not Set in AD)'}
                  </div>
                </div>
              </div>
            )}

            {updateMode === 'batch' && batchEmployees.length > 0 && (
              <div className="mt-4 rounded-xl border border-[#327864]/20 bg-[#F8FAFC] p-3.5">
                <div className="mb-2 flex items-center justify-between text-xs">
                  <span className="font-bold text-[#4C4256]">
                    Selected Employees ({batchEmployees.length})
                  </span>
                  <button
                    type="button"
                    onClick={() => setBatchEmployees([])}
                    className="font-semibold text-[#FC8473] hover:underline"
                  >
                    Clear All
                  </button>
                </div>
                <div className="flex flex-wrap gap-1.5">
                  {batchEmployees.map((u) => (
                    <span
                      key={u.alias}
                      title={`${u.email} · Current Supervisor: ${u.managerName || 'Not Set'}`}
                      className="inline-flex items-center gap-1.5 rounded-full border border-[#327864]/30 bg-white px-2.5 py-1 text-xs font-semibold text-[#4C4256] shadow-2xs"
                    >
                      <span>{u.displayName || u.name}</span>
                      <button
                        type="button"
                        onClick={() => removeBatchEmployee(u.alias)}
                        aria-label={`Remove ${u.displayName || u.name}`}
                        className="text-gray-400 hover:text-[#FC8473]"
                      >
                        <X className="h-3 w-3" />
                      </button>
                    </span>
                  ))}
                </div>
              </div>
            )}

            {/* Effective Date & Timing */}
            <div className="mt-4 grid grid-cols-1 gap-4 sm:grid-cols-2">
              <div>
                <label className="mb-1.5 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                  <Calendar className="h-3.5 w-3.5 text-[#327864]" />
                  2. Effective Date
                </label>
                <input
                  type="date"
                  value={effectiveDate}
                  onChange={(e) => setEffectiveDate(e.target.value)}
                  className="w-full rounded-xl border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>

              <div>
                <label className="mb-1.5 flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                  <Clock className="h-3.5 w-3.5 text-[#327864]" />
                  Execution Timing
                </label>
                <div className="flex gap-2">
                  <button
                    type="button"
                    onClick={() => setExecutionMode('Immediate')}
                    className={`flex-1 rounded-xl border px-3 py-2 text-xs font-bold transition ${
                      executionMode === 'Immediate'
                        ? 'border-[#327864] bg-[#327864] text-white'
                        : 'border-gray-300 bg-white text-[#4C4256] hover:bg-gray-50'
                    }`}
                  >
                    Execute Right Now
                  </button>
                  <button
                    type="button"
                    onClick={() => setExecutionMode('Scheduled')}
                    className={`flex-1 rounded-xl border px-3 py-2 text-xs font-bold transition ${
                      executionMode === 'Scheduled'
                        ? 'border-[#4C4256] bg-[#4C4256] text-white'
                        : 'border-gray-300 bg-white text-[#4C4256] hover:bg-gray-50'
                    }`}
                  >
                    Schedule Auto-Run
                  </button>
                </div>
                {executionMode === 'Scheduled' && (
                  <div className="mt-2 flex items-center gap-2">
                    <span className="text-xs font-semibold text-gray-500">Run Time (ET):</span>
                    <input
                      type="time"
                      value={scheduledTime}
                      onChange={(e) => setScheduledTime(e.target.value)}
                      className="rounded-lg border border-gray-300 px-2.5 py-1 text-xs font-semibold text-[#4C4256]"
                    />
                  </div>
                )}
              </div>
            </div>
          </div>

          {/* Card 2: Type of Status Change (Multi-Select Chips) */}
          <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
            <div className="mb-3 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
              {updateMode === 'batch'
                ? '3. Shared Change(s) to Apply to Group (Select All That Apply)'
                : '3. Type of Status Change (Select All That Apply)'}
            </div>
            <div className="flex flex-wrap gap-2">
              {(updateMode === 'batch' ? BATCH_CHANGE_TYPE_OPTIONS : CHANGE_TYPE_OPTIONS).map((opt) => {
                const active = changeTypes.includes(opt);
                return (
                  <button
                    key={opt}
                    type="button"
                    disabled={!hasTargetSelection}
                    onClick={() => toggleChangeType(opt)}
                    className={`inline-flex items-center gap-1.5 rounded-full border px-3.5 py-1.5 text-xs font-bold transition disabled:cursor-not-allowed disabled:opacity-40 ${
                      active
                        ? 'border-[#327864] bg-[#327864] text-white shadow-2xs'
                        : 'border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]/60 hover:bg-[#327864]/5'
                    }`}
                  >
                    {active && <Check className="h-3.5 w-3.5" />}
                    {opt}
                  </button>
                );
              })}
            </div>

            {/* Dynamic Detail Fields */}
            {hasTargetSelection && changeTypes.length > 0 && (
              <div className="mt-5 space-y-4 border-t border-gray-100 pt-5">
                {changeTypes.includes('Title Change') && (
                  <div>
                    <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                      New Job Title
                    </label>
                    <input
                      type="text"
                      value={newTitle}
                      onChange={(e) => setNewTitle(e.target.value)}
                      placeholder="e.g. Senior Project Manager, Associate"
                      className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    />
                  </div>
                )}

                {(changeTypes.includes('Licenses / Certs') || changeTypes.includes('Signature Change')) && (
                  <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3.5">
                    <div className="mb-2 flex items-center justify-between">
                      <span className="flex items-center gap-1.5 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                        <Award className="h-4 w-4 text-[#327864]" />
                        Licenses / Certifications Acronym (AD Fax Attribute)
                      </span>
                      {(selectedCerts.length > 0 || customCerts.trim()) && (
                        <button
                          type="button"
                          onClick={() => {
                            setSelectedCerts([]);
                            setCustomCerts('');
                          }}
                          className="text-xs font-semibold text-[#FC8473] hover:underline"
                        >
                          Clear All Certs
                        </button>
                      )}
                    </div>
                    <div className="flex flex-wrap items-center gap-2">
                      {CERTIFICATION_ACRONYMS.map((acr) => {
                        const active = selectedCerts.includes(acr);
                        return (
                          <button
                            key={acr}
                            type="button"
                            onClick={() => toggleCert(acr)}
                            className={`rounded-full border px-3 py-1 text-xs font-bold transition ${
                              active
                                ? 'border-[#327864] bg-[#327864] text-white'
                                : 'border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]'
                            }`}
                          >
                            {acr}
                          </button>
                        );
                      })}
                      <input
                        type="text"
                        value={customCerts}
                        onChange={(e) => setCustomCerts(e.target.value)}
                        placeholder="Other acronyms (e.g. AICP, PMP, ENV SP)..."
                        className="min-w-[220px] flex-1 rounded-full border border-gray-300 bg-white px-3.5 py-1 text-xs focus:border-[#327864] focus:outline-none"
                      />
                    </div>
                  </div>
                )}

                {changeTypes.includes('Department Transfer') && (
                  <div>
                    <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                      Transferring to Department
                    </label>
                    <select
                      value={newDept}
                      onChange={(e) => setNewDept(e.target.value)}
                      className="w-full rounded-xl border border-gray-300 bg-white px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    >
                      <option value="">Select department...</option>
                      {PROFILE_DEPARTMENTS.map((d) => (
                        <option key={d} value={d}>
                          {d}
                        </option>
                      ))}
                    </select>
                    {newDept === 'Other' && (
                      <input
                        type="text"
                        value={newDeptOther}
                        onChange={(e) => setNewDeptOther(e.target.value)}
                        placeholder="Specify department name..."
                        className="mt-2 w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                      />
                    )}
                  </div>
                )}

                {changeTypes.includes('Office Transfer') && (
                  <div>
                    <label className="mb-1 flex items-center gap-1.5 text-xs font-bold text-[#4C4256]">
                      <Building2 className="h-3.5 w-3.5 text-[#327864]" />
                      New Office Location (Auto-Updates Teams Operator Connect E911)
                    </label>
                    <select
                      value={newOffice}
                      onChange={(e) => setNewOffice(e.target.value)}
                      className="w-full rounded-xl border border-gray-300 bg-white px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    >
                      <option value="">Select office location...</option>
                      {PROFILE_OFFICES.map((o) => (
                        <option key={o} value={o}>
                          {o}
                        </option>
                      ))}
                    </select>
                    {newOffice === 'Other' && (
                      <input
                        type="text"
                        value={newOfficeOther}
                        onChange={(e) => setNewOfficeOther(e.target.value)}
                        placeholder="Specify office location..."
                        className="mt-2 w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                      />
                    )}
                    {resolvedOffice && (
                      <div className="mt-1.5 text-xs text-[#327864]">
                        Teams E911 Emergency Location mapping:{' '}
                        <span className="font-bold">{getTeamsLisPreview(resolvedOffice)}</span>
                      </div>
                    )}
                  </div>
                )}

                {changeTypes.includes('Supervisor Transfer') && (
                  <div className="relative">
                    <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                      New Supervisor (Live M365 Employee Picker)
                    </label>
                    <input
                      type="text"
                      value={supQuery}
                      onFocus={() => setSupDropdownOpen(true)}
                      onChange={(e) => {
                        setSupQuery(e.target.value);
                        setSupDropdownOpen(true);
                      }}
                      placeholder="Search new supervisor by name or email..."
                      className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    />
                    {supDropdownOpen && filteredSupervisors.length > 0 && (
                      <div className="absolute z-20 mt-1 max-h-52 w-full overflow-y-auto rounded-xl border border-gray-200 bg-white py-1 shadow-lg">
                        {filteredSupervisors.map((s) => (
                          <button
                            key={s.alias}
                            type="button"
                            onClick={() => {
                              setSelectedSup(s);
                              setSupQuery(`${s.displayName || s.name} (${s.email})`);
                              setSupDropdownOpen(false);
                            }}
                            className="flex w-full items-center justify-between px-3.5 py-2 text-left text-xs hover:bg-[#327864]/8"
                          >
                            <div>
                              <div className="font-bold text-[#4C4256]">{s.displayName || s.name}</div>
                              <div className="text-gray-500">{s.title || 'Staff'}</div>
                            </div>
                            <span className="font-mono text-gray-400">{s.email}</span>
                          </button>
                        ))}
                      </div>
                    )}
                  </div>
                )}

                {(changeTypes.includes('First Name Change') || changeTypes.includes('Last Name Change')) && (
                  <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                    {changeTypes.includes('First Name Change') && (
                      <div>
                        <label className="mb-1 block text-xs font-bold text-[#4C4256]">New First Name</label>
                        <input
                          type="text"
                          value={newFirstName}
                          onChange={(e) => setNewFirstName(e.target.value)}
                          className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                    )}
                    {changeTypes.includes('Last Name Change') && (
                      <div>
                        <label className="mb-1 block text-xs font-bold text-[#4C4256]">New Last Name</label>
                        <input
                          type="text"
                          value={newLastName}
                          onChange={(e) => setNewLastName(e.target.value)}
                          className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                        />
                      </div>
                    )}
                  </div>
                )}

                {changeTypes.includes('Signature Change') && (
                  <div>
                    <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                      Additional Signature Details / Notes
                    </label>
                    <textarea
                      rows={2}
                      value={signatureNotes}
                      onChange={(e) => setSignatureNotes(e.target.value)}
                      placeholder="Optional details beyond title/certifications..."
                      className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    />
                  </div>
                )}

                {changeTypes.includes('Other') && (
                  <div>
                    <label className="mb-1 block text-xs font-bold text-[#4C4256]">
                      Other Status Change Notes (Included in IT Confirmation Email)
                    </label>
                    <textarea
                      rows={2}
                      value={otherNotes}
                      onChange={(e) => setOtherNotes(e.target.value)}
                      placeholder="Describe any additional change details for IT..."
                      className="w-full rounded-xl border border-gray-300 px-3.5 py-2 text-sm focus:border-[#327864] focus:outline-none"
                    />
                  </div>
                )}
              </div>
            )}
          </div>

          {submitError && (
            <div className="flex items-start gap-2 rounded-xl border border-[#FC8473] bg-[#FC8473]/10 p-3.5 text-sm text-[#b42318]">
              <CircleAlert className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{submitError}</span>
            </div>
          )}

          {scheduledBanner && (
            <div className="flex items-start gap-2 rounded-xl border border-[#327864] bg-[#327864]/10 p-3.5 text-sm font-semibold text-[#327864]">
              <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0" />
              <span>{scheduledBanner}</span>
            </div>
          )}

          <button
            type="submit"
            disabled={!canSubmit}
            className={`inline-flex w-full items-center justify-center gap-2 rounded-xl px-5 py-3 text-sm font-bold text-white shadow-sm transition disabled:cursor-not-allowed disabled:opacity-45 ${
              isDryRun
                ? 'bg-[#536E83] hover:bg-[#445c6e]'
                : executionMode === 'Scheduled'
                  ? 'bg-[#4C4256] hover:bg-[#3b3344]'
                  : 'bg-[#327864] hover:bg-[#276050]'
            }`}
          >
            {submitting ? (
              <LoaderCircle className="h-4 w-4 animate-spin" />
            ) : (
              <Send className="h-4 w-4" />
            )}
            {updateMode === 'batch'
              ? isDryRun
                ? `Run Dry-Run Batch Simulation (${batchActionableEmployees.length} Employee${batchActionableEmployees.length === 1 ? '' : 's'})`
                : executionMode === 'Scheduled'
                  ? `Schedule Group Change (${batchActionableEmployees.length} Employees · ${effectiveDate} ${scheduledTime} ET)`
                  : `Execute & Verify Group Change (${batchActionableEmployees.length} Employee${batchActionableEmployees.length === 1 ? '' : 's'})`
              : isDryRun
                ? 'Run Dry-Run Profile Change Simulation'
                : executionMode === 'Scheduled'
                  ? `Schedule Automated Change (${effectiveDate} ${scheduledTime} ET)`
                  : 'Execute & Verify Profile Change Now'}
          </button>
        </form>

        {/* RIGHT COLUMN: Live Before->After Diff, Signature Preview & Live Stage Tracker */}
        <div className="space-y-5 lg:col-span-5">
          {/* Live Email Signature & Attribute Diff Preview */}
          <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
            <div className="mb-3 flex items-center justify-between gap-2 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
              <span className="flex items-center gap-2">
                <Sparkles className="h-4 w-4 text-[#327864]" />
                {updateMode === 'batch' ? 'Live Batch Before → After Preview' : 'Live Before → After Preview'}
              </span>
              {updateMode === 'batch' && batchEmployees.length > 0 && (
                <span className="rounded-full bg-[#327864]/12 px-2 py-0.5 text-[11px] font-bold text-[#327864]">
                  {batchActionableEmployees.length}/{batchEmployees.length} to update
                </span>
              )}
            </div>

            {updateMode === 'batch' ? (
              batchEmployees.length > 0 ? (
                batchPreviewEntries.some((e) => e.rows.length > 0 || e.selfSupWarning) ? (
                  <div className="max-h-[420px] overflow-y-auto rounded-xl border border-gray-200">
                    <table className="w-full text-left text-xs">
                      <thead className="sticky top-0 bg-[#4C4256] text-white">
                        <tr>
                          <th className="px-3 py-2 font-semibold">Employee</th>
                          <th className="px-3 py-2 font-semibold">Field</th>
                          <th className="px-3 py-2 font-semibold">Before</th>
                          <th className="px-3 py-2 font-semibold">After</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-gray-100">
                        {batchPreviewEntries.map(({ emp, rows, selfSupWarning }) =>
                          rows.length > 0 ? (
                            rows.map((r, idx) => (
                              <tr key={`${emp.alias}-${r.field}-${idx}`} className="bg-white">
                                <td className="px-3 py-2 font-bold text-[#4C4256]">
                                  {emp.displayName || emp.name}
                                </td>
                                <td className="px-3 py-2 text-gray-600">{r.field}</td>
                                <td className="px-3 py-2 text-gray-500">{r.before}</td>
                                <td className="px-3 py-2 font-bold text-[#327864]">{r.after}</td>
                              </tr>
                            ))
                          ) : (
                            <tr key={`${emp.alias}-skip`} className="bg-gray-50/70">
                              <td className="px-3 py-2 font-semibold text-gray-500">
                                {emp.displayName || emp.name}
                              </td>
                              <td colSpan={3} className="px-3 py-2 text-gray-400 italic">
                                {selfSupWarning
                                  ? 'Skipped — cannot report to themselves'
                                  : 'Skipped — already matches target value'}
                              </td>
                            </tr>
                          ),
                        )}
                      </tbody>
                    </table>
                  </div>
                ) : (
                  <div className="rounded-xl border border-dashed border-gray-300 p-4 text-center text-xs text-gray-500">
                    {batchEmployees.length} employee(s) selected. Pick one or more shared change chips on the left to preview updates.
                  </div>
                )
              ) : (
                <div className="rounded-xl border border-dashed border-gray-300 p-6 text-center text-xs text-gray-500">
                  Add employees via search or <strong>Paste Names from Email</strong> to build a group update batch.
                </div>
              )
            ) : selectedEmp ? (
              <div className="space-y-4">
                {/* Visual KEITH Email Signature Card */}
                <div className="rounded-xl border border-[#327864]/25 bg-gradient-to-br from-[#F8FAFC] to-white p-4">
                  <div className="mb-1.5 text-[10px] font-bold uppercase tracking-wider text-gray-400">
                    Resulting Outlook / M365 Signature Preview
                  </div>
                  <div className="border-l-4 border-[#327864] pl-3">
                    <div className="text-base font-bold text-[#4C4256]">{previewSigName}</div>
                    <div className="text-xs font-semibold text-[#327864]">{previewSigTitle}</div>
                    <div className="mt-1 text-xs text-gray-500">
                      KEITH · {previewSigDept} · {previewSigOffice}
                    </div>
                    <div className="mt-0.5 flex items-center gap-1 font-mono text-[11px] text-gray-400">
                      <Mail className="h-3 w-3" /> {selectedEmp.email}
                    </div>
                  </div>
                </div>

                {/* Attribute Diff Table */}
                {previewDiffs.length > 0 ? (
                  <div className="overflow-hidden rounded-xl border border-gray-200">
                    <table className="w-full text-left text-xs">
                      <thead className="bg-[#4C4256] text-white">
                        <tr>
                          <th className="px-3 py-2 font-semibold">Field</th>
                          <th className="px-3 py-2 font-semibold">Before</th>
                          <th className="px-3 py-2 font-semibold">After</th>
                        </tr>
                      </thead>
                      <tbody className="divide-y divide-gray-100">
                        {previewDiffs.map((row) => (
                          <tr key={row.field} className="bg-white">
                            <td className="px-3 py-2 font-bold text-[#4C4256]">{row.field}</td>
                            <td className="px-3 py-2 text-gray-500">{row.before}</td>
                            <td className="px-3 py-2 font-bold text-[#327864]">{row.after}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                ) : (
                  <div className="rounded-xl border border-dashed border-gray-300 p-4 text-center text-xs text-gray-500">
                    Select one or more Status Change chips on the left to preview automated AD & M365 updates.
                  </div>
                )}
              </div>
            ) : (
              <div className="rounded-xl border border-dashed border-gray-300 p-6 text-center text-xs text-gray-500">
                Choose an employee to inspect their live AD/M365 profile and preview changes.
              </div>
            )}
          </div>

          {/* Live 6-Stage Verification Progress */}
          {activeJob && (
            <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
              <div className="mb-3 flex items-center justify-between">
                <div>
                  <div className="text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                    Live Automation Progress · {activeJob.jobId}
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
                          : st.status === 'warning'
                            ? 'border-amber-300 bg-amber-50/70'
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
                <div className="mt-3 max-h-36 overflow-y-auto rounded-xl bg-[#1f1b24] p-3 font-mono text-[11px] text-[#A0DDCF]">
                  {activeJob.logs.map((line, i) => (
                    <div key={i}>{line}</div>
                  ))}
                </div>
              )}
            </div>
          )}

          {/* Scheduled Profile Changes Queue */}
          {scheduledJobs.length > 0 && (
            <div className="rounded-2xl border border-gray-200 bg-white p-5 shadow-2xs">
              <div className="mb-3 text-xs font-bold uppercase tracking-wider text-[#4C4256]">
                Scheduled Future Profile Changes ({scheduledJobs.length})
              </div>
              <div className="space-y-2.5">
                {scheduledJobs.map((j) => (
                  <div
                    key={j.jobId}
                    className="flex items-center justify-between gap-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3 text-xs"
                  >
                    <div className="min-w-0">
                      <div className="truncate font-bold text-[#4C4256]">{j.employeeName}</div>
                      <div className="truncate text-gray-500">{j.summary}</div>
                      <div className="mt-0.5 text-[11px] font-semibold text-[#536E83]">
                        Scheduled: {new Date(j.scheduledForUtc).toLocaleString()}
                      </div>
                    </div>
                    <div className="flex shrink-0 items-center gap-1.5">
                      <button
                        type="button"
                        onClick={() => void handleRunScheduledNow(j.jobId)}
                        className="inline-flex items-center gap-1 rounded-lg bg-[#327864] px-2.5 py-1.5 font-bold text-white hover:bg-[#276050]"
                      >
                        <Play className="h-3 w-3" /> Run Now
                      </button>
                      <button
                        type="button"
                        onClick={() => void handleCancelScheduled(j.jobId)}
                        className="rounded-lg border border-gray-300 bg-white px-2 py-1.5 font-semibold text-gray-600 hover:bg-gray-100"
                      >
                        Cancel
                      </button>
                    </div>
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