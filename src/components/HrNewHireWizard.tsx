/**
 * HrNewHireWizard.tsx
 * ---------------------------------------------------------------------------
 * Part 1 of the 1-Form, 2-Part KEITH Onboarding Workflow (HR New Hire Wizard).
 * Clean 4-step card wizard on a bright #F8FAFC canvas with zero IT/AD jargon.
 * ---------------------------------------------------------------------------
 */

import { useCallback, useEffect, useId, useMemo, useState } from 'react';
import { ONBOARD_DRIVE_ACCESS_OPTIONS } from '../types/portal';
import {
  Award,
  Briefcase,
  Building2,
  Calendar,
  Check,
  ChevronLeft,
  ChevronRight,
  CircleCheck,
  FlaskConical,
  HardDrive,
  Laptop,
  LoaderCircle,
  Mail,
  MapPin,
  RefreshCw,
  Search,
  Send,
  ShieldAlert,
  ShieldCheck,
  Smartphone,
  Sparkles,
  UserPlus,
  Users,
  Video,
  X,
} from 'lucide-react';
import type { EntraUser } from './KeithOffboardModal';
import LiveSubmissionProgress, {
  formatElapsedSeconds,
  useStagedSubmissionProgress,
  type ServerTimingsMs,
} from './LiveSubmissionProgress';

const PART1_SUBMIT_STAGES = [
  'Validating hire details & reserved email',
  'Saving request to KEITH portal queue',
  'Notifying IT in Microsoft Teams',
  'Finalizing handoff receipt',
];
import {
  CERTIFICATION_ACRONYMS,
  EMPLOYMENT_TYPE_OPTIONS,
  HARDWARE_PROVIDE_OPTIONS,
  OFFICE_FOB_OPTIONS,
  OFFICE_KEY_OPTIONS,
  ONBOARD_DISTRIBUTION_LISTS,
  ONBOARD_M365_GROUPS,
  ORIENTATION_MODE_OPTIONS,
  OTHER_EQUIPMENT_OPTIONS,
  PORTAL_DEPARTMENTS,
  PORTAL_LOCATIONS,
  PORTAL_REMOTE_LOCATIONS,
  Q7_SUPERVISOR_NAMES,
  type AliasCollisionResult,
  type HrNewHireInput,
  type PortalSubmissionRecord,
  type PortalUser,
} from '../types/portal';
import {
  buildDisplayNameFromHr,
  computeSuggestedHrGroups,
  getRequestedMobileEquipment,
  isPersonalPhoneAppsRequested,
  isStartingWithin48Hours,
  resolveAliasWithCollision,
  resolveEffectiveLocation,
} from '../utils/keithPortalBuilders';

export function createDefaultHrInput(): HrNewHireInput {
  return {
    firstName: '',
    middleName: '',
    lastName: '',
    professionalTitle: '',
    employmentType: 'Full-Time',
    orientationMode: 'In-Person',
    transitionNotes: '',
    proposedEmail: '',
    emailCollisionNote: '',
    isPrimaryEmailAvailable: true,
    certifications: [],
    certificationCustomText: '',
    startDate: '',
    department: 'Civil',
    supervisorName: '',
    supervisorAlias: '',
    supervisorEmail: '',
    supervisorIsOther: false,
    supervisorOtherText: '',
    location: 'Corporate Office',
    locationOtherText: '',
    remoteLocation: '',
    remoteLocationOtherText: '',
    fieldCrew: 'No',
    personalEmail: '',
    officeFob: 'Yes',
    officeKeys: ['Corporate Office'],
    officeKeysOtherText: '',
    provideComputer: 'Yes',
    provideComputerOtherText: '',
    provideRemoteWorkstation: 'No',
    provideRemoteWorkstationOtherText: '',
    shippingAddress: '',
    otherEquipment: ['Not Applicable'],
    otherEquipmentText: '',
    installMobileApps: 'No',
    m365Groups: computeSuggestedHrGroups('Corporate Office', 'Civil'),
    m365GroupOtherText: '',
    distributionLists: [],
    excludeFromKnowBe4: false,
    requestedDrives: [],
    noAdditionalDriveAccess: false,
    restrictedDrivesConfirmed: false,
    driveAccessApprovalNote: '',
    notes: '',
  };
}

interface SupervisorChoice {
  key: string;
  displayName: string;
  alias: string;
  email: string;
  title?: string;
  department?: string;
  isPrioritized: boolean;
}

const WIZARD_STEPS = [
  { step: 1, title: 'Identity & Role', subtitle: 'Name, title, start date & manager', icon: UserPlus },
  { step: 2, title: 'Location & Field Crew', subtitle: 'Office assignment & field status', icon: MapPin },
  { step: 3, title: 'Access, Equipment & Mobile', subtitle: 'Fobs, keys, workstation & apps', icon: Laptop },
  { step: 4, title: 'Groups, Training & Notes', subtitle: 'Email groups, KnowBe4 & handoff', icon: Users },
] as const;

export interface HrNewHireWizardProps {
  currentUser: PortalUser;
  directory: EntraUser[];
  editingSubmission?: PortalSubmissionRecord | null;
  /** Controlled Dry-Run flag synced with the top bar when IT admin is signed in. */
  isDryRunMode?: boolean;
  onChangeDryRunMode?: (enabled: boolean) => void;
  onCancelEdit?: () => void;
  onSubmitted: (record: PortalSubmissionRecord, wasEdit: boolean) => void;
  onNavigateHistory?: () => void;
}

export default function HrNewHireWizard({
  currentUser,
  directory,
  editingSubmission,
  isDryRunMode,
  onChangeDryRunMode,
  onCancelEdit,
  onSubmitted,
  onNavigateHistory,
}: HrNewHireWizardProps) {
  const uid = useId();
  const isEditing = Boolean(editingSubmission?.handoffId);

  const [step, setStep] = useState<1 | 2 | 3 | 4>(1);
  const [form, setForm] = useState<HrNewHireInput>(() =>
    editingSubmission?.hrData ? { ...createDefaultHrInput(), ...editingSubmission.hrData } : createDefaultHrInput(),
  );
  const [internalDryRun, setInternalDryRun] = useState<boolean>(
    Boolean(editingSubmission?.isDryRun ?? isDryRunMode ?? false),
  );
  const dryRunActive = isEditing
    ? Boolean(editingSubmission?.isDryRun)
    : typeof isDryRunMode === 'boolean'
      ? isDryRunMode
      : internalDryRun;
  const setDryRunActive = (next: boolean) => {
    setInternalDryRun(next);
    onChangeDryRunMode?.(next);
  };

  const [aliasChecking, setAliasChecking] = useState(false);
  const [aliasResult, setAliasResult] = useState<AliasCollisionResult | null>(null);

  const [supQuery, setSupQuery] = useState('');
  const [supOpen, setSupOpen] = useState(false);
  const [otherGroupChecked, setOtherGroupChecked] = useState(() =>
    Boolean(editingSubmission?.hrData?.m365GroupOtherText?.trim()),
  );
  const [submitting, setSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const [completedRecord, setCompletedRecord] = useState<PortalSubmissionRecord | null>(null);
  const [groupsTouched, setGroupsTouched] = useState(isEditing);
  const submitProgress = useStagedSubmissionProgress(PART1_SUBMIT_STAGES.length);

  // Sync form if caller selects another record to edit
  useEffect(() => {
    if (editingSubmission?.hrData) {
      setForm({
        ...createDefaultHrInput(),
        ...editingSubmission.hrData,
        employmentType: editingSubmission.employmentType || editingSubmission.hrData.employmentType || 'Full-Time',
        orientationMode: editingSubmission.orientationMode || editingSubmission.hrData.orientationMode || 'In-Person',
        transitionNotes: editingSubmission.transitionNotes ?? editingSubmission.hrData.transitionNotes ?? '',
      });
      setOtherGroupChecked(Boolean(editingSubmission.hrData.m365GroupOtherText?.trim()));
      setGroupsTouched(true);
      setStep(1);
      setCompletedRecord(null);
      setSubmitError(null);
    }
  }, [editingSubmission]);

  // Live Email Availability Check (debounced 450ms when First & Last Name >= 2 chars)
  const runLiveEmailCheck = useCallback(
    async (first: string, middle: string, last: string) => {
      if (first.trim().length < 2 || last.trim().length < 2) {
        setAliasResult(null);
        return;
      }
      setAliasChecking(true);
      try {
        const result = await resolveAliasWithCollision(first, last, directory, {
          middleName: middle,
          excludeHandoffId: editingSubmission?.handoffId,
        });
        setAliasResult(result);
      } finally {
        setAliasChecking(false);
      }
    },
    [directory, editingSubmission?.handoffId],
  );

  useEffect(() => {
    if (form.firstName.trim().length < 2 || form.lastName.trim().length < 2) {
      setAliasResult(null);
      setAliasChecking(false);
      return;
    }
    const timer = setTimeout(() => {
      void runLiveEmailCheck(form.firstName, form.middleName, form.lastName);
    }, 450);
    return () => clearTimeout(timer);
  }, [form.firstName, form.middleName, form.lastName, runLiveEmailCheck]);

  // Auto-suggest matching Office/Department M365 group chips until manually modified
  useEffect(() => {
    if (groupsTouched) return;
    setForm((prev) => ({
      ...prev,
      m365Groups: computeSuggestedHrGroups(prev.location, prev.department),
    }));
  }, [form.location, form.department, groupsTouched]);

  // Prioritized Q7 supervisors first + remaining live active AD employees
  const supervisorChoices = useMemo<SupervisorChoice[]>(() => {
    const normalize = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, '');
    const prioritizedSet = new Set(Q7_SUPERVISOR_NAMES.map(normalize));
    const dirByNorm = new Map<string, EntraUser>();
    for (const u of directory) {
      dirByNorm.set(normalize(u.displayName), u);
    }

    const usedKeys = new Set<string>();
    const list: SupervisorChoice[] = [];

    for (const q7Name of Q7_SUPERVISOR_NAMES) {
      const norm = normalize(q7Name);
      // Handle Paul Wineberg / Paul Weinberg gracefully
      const hit =
        dirByNorm.get(norm) ??
        (norm === 'paulweinberg' ? dirByNorm.get('paulwineberg') : undefined) ??
        directory.find((u) => normalize(u.displayName).includes(norm));
      const key = hit ? `ad:${hit.alias}` : `q7:${norm}`;
      if (usedKeys.has(key)) continue;
      usedKeys.add(key);
      list.push({
        key,
        displayName: hit?.displayName || q7Name,
        alias: hit?.alias || q7Name.toLowerCase().replace(/[^a-z]/g, ''),
        email: hit?.mail || '',
        title: hit?.jobTitle,
        department: hit?.department,
        isPrioritized: true,
      });
    }

    for (const u of directory) {
      const key = `ad:${u.alias}`;
      if (usedKeys.has(key)) continue;
      usedKeys.add(key);
      list.push({
        key,
        displayName: u.displayName,
        alias: u.alias,
        email: u.mail,
        title: u.jobTitle,
        department: u.department,
        isPrioritized: prioritizedSet.has(normalize(u.displayName)),
      });
    }

    return list;
  }, [directory]);

  const filteredSupervisors = useMemo(() => {
    const q = supQuery.trim().toLowerCase();
    if (!q) return supervisorChoices;
    return supervisorChoices.filter((s) =>
      `${s.displayName} ${s.alias} ${s.email} ${s.title ?? ''} ${s.department ?? ''}`.toLowerCase().includes(q),
    );
  }, [supervisorChoices, supQuery]);

  const urgentStart = isStartingWithin48Hours(form.startDate);
  const fullName = buildDisplayNameFromHr(form);
  const showRemoteSubLocation = form.location === 'Remote' || form.location === 'Other';
  const showPersonalEmail = form.fieldCrew === 'Yes';
  const showShippingAddress = form.provideComputer !== 'No' || form.provideRemoteWorkstation !== 'No';
  const requestedMobileItems = useMemo(() => getRequestedMobileEquipment(form), [form]);
  const personalAppsRequested = isPersonalPhoneAppsRequested(form);
  const emailCheckEligible = form.firstName.trim().length >= 2 && form.lastName.trim().length >= 2;
  const emailPrimaryFree = Boolean(aliasResult && !aliasResult.collisionDetected && aliasResult.isPrimaryAvailable !== false);
  const resolvedEmailDisplay = aliasResult?.effectiveEmail || '';
  const emailFallbackMessage =
    aliasResult && !emailPrimaryFree
      ? aliasResult.ruleUsed === 'firstNameLastInitial'
        ? `Assigned ${aliasResult.effectiveEmail} (first name + last initial) because ${aliasResult.primaryEmail} is already taken`
        : aliasResult.explanation ||
          `Assigned ${aliasResult.effectiveEmail} because ${aliasResult.primaryEmail} is already taken`
      : '';

  // Step-level validation
  const stepErrors = useMemo(() => {
    const e1: string[] = [];
    if (!form.firstName.trim()) e1.push('First Name is required.');
    if (!form.lastName.trim()) e1.push('Last Name is required.');
    if (!form.professionalTitle.trim()) e1.push('Professional Title is required.');
    if (!form.startDate) e1.push('Starting Date is required.');
    if (!form.department) e1.push('Department is required.');
    if (form.supervisorIsOther) {
      if (!form.supervisorOtherText.trim()) e1.push('Enter the supervisor name under Other.');
    } else if (!form.supervisorName.trim()) {
      e1.push('Select a Supervisor.');
    }

    const e2: string[] = [];
    if (!form.location) e2.push('Location is required.');
    if (form.location === 'Other' && !form.locationOtherText.trim()) {
      e2.push('Specify the Other office location.');
    }
    if (showRemoteSubLocation && !form.remoteLocation) {
      e2.push('Specify Remote Location.');
    }
    if (form.fieldCrew === 'Yes') {
      const email = form.personalEmail.trim();
      if (!email || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
        e2.push('Valid Personal Email Address is required for Field Crew employees.');
      }
    }

    const e3: string[] = [];
    if (form.officeKeys.includes('Other') && !form.officeKeysOtherText.trim()) {
      e3.push('Specify the Other office key needed.');
    }
    if (form.provideComputer === 'Other' && !form.provideComputerOtherText.trim()) {
      e3.push('Specify computer details under Other.');
    }
    if (form.provideRemoteWorkstation === 'Other' && !form.provideRemoteWorkstationOtherText.trim()) {
      e3.push('Specify remote workstation details under Other.');
    }

    const e4: string[] = [];
    if (otherGroupChecked && !form.m365GroupOtherText.trim()) {
      e4.push('Enter the Other Microsoft 365 Group name or uncheck Other.');
    }
    const hrRestrictedDrives = !form.noAdditionalDriveAccess
      ? ONBOARD_DRIVE_ACCESS_OPTIONS.filter((d) => d.approvalRequired && (form.requestedDrives ?? []).includes(d.adGroup))
      : [];
    if (hrRestrictedDrives.length > 0 && !form.restrictedDrivesConfirmed) {
      e4.push('Confirm leadership approval for the selected restricted network drive(s), or uncheck them.');
    }

    return { 1: e1, 2: e2, 3: e3, 4: e4 };
  }, [form, showRemoteSubLocation, otherGroupChecked]);

  const currentStepErrors = stepErrors[step];
  const allErrors = [...stepErrors[1], ...stepErrors[2], ...stepErrors[3], ...stepErrors[4]];

  const toggleCert = (acronym: string) => {
    setForm((prev) => {
      const exists = prev.certifications.includes(acronym);
      return {
        ...prev,
        certifications: exists ? prev.certifications.filter((c) => c !== acronym) : [...prev.certifications, acronym],
      };
    });
  };

  const toggleOfficeKey = (keyName: string) => {
    setForm((prev) => {
      if (keyName === 'No Key') {
        return {
          ...prev,
          officeKeys: prev.officeKeys.includes('No Key') ? [] : ['No Key'],
          officeKeysOtherText: '',
        };
      }
      const withoutNoKey = prev.officeKeys.filter((k) => k !== 'No Key');
      const exists = withoutNoKey.includes(keyName);
      const next = exists ? withoutNoKey.filter((k) => k !== keyName) : [...withoutNoKey, keyName];
      return {
        ...prev,
        officeKeys: next.length ? next : ['No Key'],
        officeKeysOtherText: keyName === 'Other' && exists ? '' : prev.officeKeysOtherText,
      };
    });
  };

  const toggleOtherEquipment = (item: string) => {
    setForm((prev) => {
      if (item === 'Not Applicable') {
        return {
          ...prev,
          otherEquipment: ['Not Applicable'],
          otherEquipmentText: '',
        };
      }
      const cleaned = prev.otherEquipment.filter((x) => x !== 'Not Applicable');
      const exists = cleaned.includes(item);
      const next = exists ? cleaned.filter((x) => x !== item) : [...cleaned, item];
      return {
        ...prev,
        otherEquipment: next.length ? next : ['Not Applicable'],
        otherEquipmentText: item === 'Other' && exists ? '' : prev.otherEquipmentText,
      };
    });
  };

  const toggleM365Group = (groupName: string) => {
    setGroupsTouched(true);
    setForm((prev) => ({
      ...prev,
      m365Groups: prev.m365Groups.includes(groupName)
        ? prev.m365Groups.filter((g) => g !== groupName)
        : [...prev.m365Groups, groupName],
    }));
  };

  const toggleDistributionList = (dlName: string) => {
    setForm((prev) => ({
      ...prev,
      distributionLists: prev.distributionLists.includes(dlName)
        ? prev.distributionLists.filter((d) => d !== dlName)
        : [...prev.distributionLists, dlName],
    }));
  };

  const handleSubmit = async () => {
    if (allErrors.length > 0 || submitting) return;
    setSubmitting(true);
    setSubmitError(null);
    submitProgress.start([260, 750, 1500]);

    // Stage 1: Ensure alias check is resolved before submit if user clicked quickly
    let resolvedAlias = aliasResult;
    if (!resolvedAlias && form.firstName.trim().length >= 2 && form.lastName.trim().length >= 2) {
      resolvedAlias = await resolveAliasWithCollision(form.firstName, form.lastName, directory, {
        middleName: form.middleName,
        excludeHandoffId: editingSubmission?.handoffId,
      });
      setAliasResult(resolvedAlias);
    }

    submitProgress.setStage(1);

    const reservedEmail = resolvedAlias?.effectiveEmail || form.proposedEmail || '';
    const isPrimaryAvail = resolvedAlias ? resolvedAlias.isPrimaryAvailable !== false && !resolvedAlias.collisionDetected : true;
    const collisionNote = resolvedAlias?.explanation || resolvedAlias?.collisionReason || '';

    const enrichedHrData: HrNewHireInput = {
      ...form,
      employmentType: form.employmentType || 'Full-Time',
      orientationMode: form.orientationMode || 'In-Person',
      transitionNotes: form.transitionNotes.trim(),
      proposedEmail: reservedEmail,
      emailCollisionNote: collisionNote,
      isPrimaryEmailAvailable: isPrimaryAvail,
      m365GroupOtherText: otherGroupChecked ? form.m365GroupOtherText.trim() : '',
      requestedDrives: form.noAdditionalDriveAccess ? [] : (form.requestedDrives ?? []),
      noAdditionalDriveAccess: Boolean(form.noAdditionalDriveAccess),
      restrictedDrivesConfirmed: form.noAdditionalDriveAccess ? false : Boolean(form.restrictedDrivesConfirmed),
      driveAccessApprovalNote: form.noAdditionalDriveAccess ? '' : (form.driveAccessApprovalNote ?? '').trim(),
    };

    const payloadBody = {
      handoffId: editingSubmission?.handoffId,
      isDryRun: dryRunActive,
      hrData: enrichedHrData,
      employeeName: fullName,
      proposedEmail: reservedEmail,
      assignedEmail: reservedEmail,
      emailCollisionNote: collisionNote,
      isPrimaryEmailAvailable: isPrimaryAvail,
      employmentType: enrichedHrData.employmentType,
      orientationMode: enrichedHrData.orientationMode,
      transitionNotes: enrichedHrData.transitionNotes,
      installMobileApps: enrichedHrData.installMobileApps,
      title: form.professionalTitle.trim(),
      department: form.department,
      location: resolveEffectiveLocation(form),
      startDate: form.startDate,
      submittedByName: currentUser.displayName,
      submittedByEmail: currentUser.email,
      portalOrigin: 'https://keith-dc01:8765',
    };

    try {
      const endpoint = isEditing ? '/api/onboard/hr-edit' : '/api/onboard/hr-submit';
      const method = isEditing ? 'PATCH' : 'POST';
      const res = await fetch(endpoint, {
        method,
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'x-keith-user-email': currentUser.email,
          'x-keith-user-role': currentUser.role,
        },
        body: JSON.stringify(payloadBody),
      });
      submitProgress.setStage(2);
      const text = await res.text();
      if (!res.ok) {
        throw new Error(text || `HTTP ${res.status}`);
      }
      submitProgress.setStage(3);
      const parsed = JSON.parse(text) as { record?: PortalSubmissionRecord; timingsMs?: ServerTimingsMs };
      if (!parsed.record) {
        throw new Error('Server did not return a valid submission record.');
      }
      submitProgress.complete(parsed.timingsMs ?? null);
      setCompletedRecord(parsed.record);
      onSubmitted(parsed.record, isEditing);
    } catch (err) {
      const msg = err instanceof Error ? err.message : 'Unable to submit new hire request.';
      setSubmitError(msg);
      submitProgress.fail(msg);
    } finally {
      setSubmitting(false);
    }
  };

  const resetWizard = () => {
    setForm(createDefaultHrInput());
    setAliasResult(null);
    setOtherGroupChecked(false);
    setGroupsTouched(false);
    setStep(1);
    setCompletedRecord(null);
    setSubmitError(null);
    submitProgress.reset();
    onCancelEdit?.();
  };

  if (completedRecord) {
    const recEmail = completedRecord.assignedEmail || completedRecord.proposedEmail || '';
    const recIsDryRun = Boolean(completedRecord.isDryRun);
    return (
      <div className="mx-auto max-w-4xl px-6 py-8">
        <div
          className={`overflow-hidden rounded-2xl border bg-white shadow-sm ${
            recIsDryRun ? 'border-amber-300' : 'border-[#327864]/30'
          }`}
        >
          <div className={`px-6 py-5 text-white ${recIsDryRun ? 'bg-amber-600' : 'bg-[#327864]'}`}>
            <div className="flex items-center gap-3">
              <div className="flex h-11 w-11 items-center justify-center rounded-xl bg-white/15">
                {recIsDryRun ? (
                  <FlaskConical className="h-6 w-6 text-amber-100" />
                ) : (
                  <CircleCheck className="h-6 w-6 text-[#A0DDCF]" />
                )}
              </div>
              <div>
                <h2 className="text-lg font-bold">
                  {recIsDryRun
                    ? '[DRY-RUN SIMULATION] Test New Hire Queued for IT Dry-Run'
                    : isEditing
                      ? 'New Hire Request Updated'
                      : 'New Hire Request Sent for IT Completion'}
                </h2>
                <p className={`text-xs ${recIsDryRun ? 'text-amber-100' : 'text-[#A0DDCF]'}`}>
                  Handoff Reference: {completedRecord.handoffId}
                  {submitProgress.state.elapsedMs > 0 && (
                    <span className="ml-2 inline-flex rounded-full bg-white/15 px-2 py-0.5 font-mono text-[11px] font-bold text-white">
                      Completed in {formatElapsedSeconds(submitProgress.state.elapsedMs)}
                    </span>
                  )}
                </p>
              </div>
            </div>
          </div>

          <div className="space-y-4 p-6 text-sm text-[#1f1b24]">
            <p className="text-gray-600">
              <strong>{completedRecord.employeeName}</strong> ({completedRecord.title} · {completedRecord.department}) has
              been queued for KEITH IT setup
              {recIsDryRun
                ? ' in Dry-Run Simulation mode. Part 2 will be locked to Dry-Run and this test record can be deleted in 1 click.'
                : ' and our IT team has been notified automatically.'}
            </p>

            <div className="grid grid-cols-1 gap-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-4 sm:grid-cols-2 lg:grid-cols-4">
              <div>
                <p className="text-[11px] font-semibold uppercase tracking-wide text-gray-500">Status</p>
                <span
                  className={`mt-1 inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-xs font-semibold text-white ${
                    recIsDryRun ? 'bg-amber-600' : 'bg-[#536E83]'
                  }`}
                >
                  {recIsDryRun ? 'Dry-Run · Awaiting IT' : 'Awaiting IT Setup'}
                </span>
              </div>
              <div>
                <p className="text-[11px] font-semibold uppercase tracking-wide text-gray-500">Reserved KEITH Email</p>
                <p className="mt-1 font-mono text-xs font-bold text-[#327864]">
                  {recEmail || 'Pending IT Assignment'}
                </p>
              </div>
              <div>
                <p className="text-[11px] font-semibold uppercase tracking-wide text-gray-500">Employment &amp; Orientation</p>
                <p className="mt-1 text-xs font-semibold text-[#4C4256]">
                  {completedRecord.employmentType || form.employmentType} · {completedRecord.orientationMode || form.orientationMode}
                </p>
              </div>
              <div>
                <p className="text-[11px] font-semibold uppercase tracking-wide text-gray-500">Start Date &amp; Location</p>
                <p className="mt-1 text-xs font-medium text-[#1f1b24]">
                  {completedRecord.startDate} · {completedRecord.location}
                </p>
              </div>
            </div>

            <div className="flex flex-wrap items-center justify-end gap-3 pt-2">
              {onNavigateHistory && (
                <button
                  type="button"
                  onClick={onNavigateHistory}
                  className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-4 py-2 text-sm font-semibold text-[#4C4256] hover:bg-gray-50"
                >
                  View Submitted Hires &amp; Dates
                </button>
              )}
              <button
                type="button"
                onClick={resetWizard}
                className="inline-flex items-center gap-1.5 rounded-lg bg-[#327864] px-4 py-2 text-sm font-semibold text-white shadow-sm hover:bg-[#286352]"
              >
                <UserPlus className="h-4 w-4" /> Submit Another New Hire
              </button>
            </div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="min-h-full bg-[#F8FAFC] px-5 py-4">
      <div className="mx-auto max-w-[1440px]">
        <div className="grid grid-cols-1 items-start gap-4 xl:grid-cols-[minmax(0,1fr)_340px]">
          {/* ==================== LEFT COLUMN: 4-STEP WIZARD ==================== */}
          <div className="space-y-3.5">
            {/* Top Hero Banner + Dry-Run Toggle + Step Indicator */}
            <div
              className={`overflow-hidden rounded-2xl border bg-white shadow-sm ${
                dryRunActive ? 'border-amber-300 ring-1 ring-amber-300/60' : 'border-gray-200'
              }`}
            >
              <div className="flex flex-wrap items-center justify-between gap-3 border-b border-gray-100 px-5 py-3">
                <div className="flex items-center gap-2.5">
                  <div
                    className={`flex h-9 w-9 items-center justify-center rounded-xl text-white shadow-sm ${
                      dryRunActive ? 'bg-amber-500' : 'bg-[#327864]'
                    }`}
                  >
                    {dryRunActive ? <FlaskConical className="h-4 w-4" /> : <UserPlus className="h-4 w-4" />}
                  </div>
                  <div>
                    <h2 className="text-base font-bold leading-tight text-[#4C4256]">
                      {isEditing ? `Edit Request: ${editingSubmission?.employeeName}` : 'New Hire Onboarding Request'}
                    </h2>
                    <p className="text-[11px] text-gray-500">
                      4-step intake handoff to KEITH IT · editable anytime before provisioning completes.
                    </p>
                  </div>
                </div>

                <div className="flex flex-wrap items-center gap-2">
                  {/* End-to-End Dry-Run Simulation Toggle */}
                  {!isEditing && (
                    <button
                      type="button"
                      role="switch"
                      aria-checked={dryRunActive}
                      onClick={() => setDryRunActive(!dryRunActive)}
                      data-testid="hr-dry-run-toggle"
                      className={`inline-flex items-center gap-2 rounded-full border px-2.5 py-1 text-xs font-bold transition ${
                        dryRunActive
                          ? 'border-amber-400 bg-amber-100 text-amber-900 shadow-2xs'
                          : 'border-gray-200 bg-[#F8FAFC] text-[#4C4256] hover:border-amber-300'
                      }`}
                    >
                      <FlaskConical className={`h-3.5 w-3.5 ${dryRunActive ? 'text-amber-600' : 'text-gray-400'}`} />
                      <span>Dry-Run Simulation</span>
                      <span
                        className={`inline-flex h-4 w-7 items-center rounded-full p-0.5 transition ${
                          dryRunActive ? 'bg-amber-500 justify-end' : 'bg-gray-300 justify-start'
                        }`}
                      >
                        <span className="h-3 w-3 rounded-full bg-white shadow-xs" />
                      </span>
                    </button>
                  )}

                  {urgentStart && (
                    <span className="inline-flex items-center gap-1 rounded-full bg-[#FC8473] px-2.5 py-0.5 text-[11px] font-bold text-white shadow-sm">
                      <ShieldAlert className="h-3 w-3" /> Urgent (&le;48h)
                    </span>
                  )}
                  {isEditing && onCancelEdit && (
                    <button
                      type="button"
                      onClick={resetWizard}
                      className="rounded-lg border border-gray-300 bg-white px-2.5 py-1 text-xs font-semibold text-[#4C4256] hover:bg-gray-50"
                    >
                      Cancel Edit
                    </button>
                  )}
                </div>
              </div>

              {dryRunActive && (
                <div
                  data-testid="hr-dry-run-banner"
                  className="flex items-center gap-2 border-b border-amber-200 bg-amber-50 px-5 py-1.5 text-[11.5px] text-amber-950"
                >
                  <FlaskConical className="h-3.5 w-3.5 shrink-0 text-amber-600" />
                  <span className="truncate">
                    <strong className="uppercase tracking-wide text-amber-800">DRY-RUN SIMULATION MODE</strong> — Prefixes Teams with <code>[DRY-RUN SIMULATION]</code>, locks IT Part 2 to Dry-Run, 1-click deletable.
                  </span>
                </div>
              )}

              {/* 4-Step Turquoise & Primary Green Progress Track */}
              <nav aria-label="Onboarding wizard steps" className="grid grid-cols-2 divide-y divide-gray-100 bg-[#F8FAFC] sm:grid-cols-4 sm:divide-x sm:divide-y-0">
                {WIZARD_STEPS.map((item) => {
                  const Icon = item.icon;
                  const isCurrent = step === item.step;
                  const isDone = step > item.step && stepErrors[item.step].length === 0;
                  return (
                    <button
                      key={item.step}
                      type="button"
                      onClick={() => setStep(item.step)}
                      className={`flex items-center gap-2.5 px-3 py-2 text-left transition ${
                        isCurrent ? 'border-b-[3px] border-[#327864] bg-white' : 'hover:bg-white/80'
                      }`}
                    >
                      <span
                        className={`flex h-7 w-7 shrink-0 items-center justify-center rounded-full text-xs font-bold transition ${
                          isCurrent
                            ? 'bg-[#327864] text-white ring-3 ring-[#A0DDCF]/50'
                            : isDone
                              ? 'bg-[#A0DDCF] text-[#1f1b24]'
                              : 'bg-gray-200 text-gray-600'
                        }`}
                      >
                        {isDone ? <Check className="h-3.5 w-3.5" /> : item.step}
                      </span>
                      <span className="min-w-0">
                        <span className="flex items-center gap-1 text-xs font-bold text-[#4C4256]">
                          <Icon className="h-3.5 w-3.5 shrink-0 text-[#327864]" />
                          <span className="truncate">{item.title}</span>
                        </span>
                        <span className="block truncate text-[10.5px] text-gray-500">{item.subtitle}</span>
                      </span>
                    </button>
                  );
                })}
              </nav>
            </div>

            {/* Active Step Card */}
            <div className="rounded-2xl border border-gray-200 bg-white p-4 sm:p-5 shadow-sm">
              {/* ==================== STEP 1: IDENTITY & ROLE ==================== */}
              {step === 1 && (
                <div className="space-y-3.5" data-testid="hr-step-1">
                  <div className="border-b border-gray-100 pb-2">
                    <h3 className="text-sm font-bold text-[#4C4256]">Step 1 — Identity &amp; Role</h3>
                    <p className="text-[11px] text-gray-500">Legal name, employment type, orientation preference, title, start date, department, and supervisor.</p>
                  </div>

                  <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
                    <div>
                      <label htmlFor={`${uid}-fn`} className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                        Employee First Name <span className="text-[#FC8473]">*</span>
                      </label>
                      <input
                        id={`${uid}-fn`}
                        type="text"
                        value={form.firstName}
                        onChange={(e) => setForm((p) => ({ ...p, firstName: e.target.value }))}
                        placeholder="e.g. Jordan"
                        className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                      />
                    </div>
                    <div>
                      <label htmlFor={`${uid}-mn`} className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                        Middle Name <span className="font-normal normal-case text-gray-400">(optional)</span>
                      </label>
                      <input
                        id={`${uid}-mn`}
                        type="text"
                        value={form.middleName}
                        onChange={(e) => setForm((p) => ({ ...p, middleName: e.target.value }))}
                        placeholder="e.g. M."
                        className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                      />
                    </div>
                    <div>
                      <label htmlFor={`${uid}-ln`} className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                        Last Name <span className="text-[#FC8473]">*</span>
                      </label>
                      <input
                        id={`${uid}-ln`}
                        type="text"
                        value={form.lastName}
                        onChange={(e) => setForm((p) => ({ ...p, lastName: e.target.value }))}
                        placeholder="e.g. Rivera"
                        className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                      />
                    </div>
                  </div>

                  {/* Step 1 — Live Email Availability Check Box */}
                  <div
                    data-testid="hr-live-email-check"
                    className={`rounded-xl border px-3.5 py-2.5 transition ${
                      !emailCheckEligible
                        ? 'border-gray-200 bg-[#F8FAFC]'
                        : aliasChecking
                          ? 'border-[#536E83]/30 bg-[#536E83]/5'
                          : emailPrimaryFree
                            ? 'border-[#327864]/35 bg-[#327864]/[0.06]'
                            : 'border-amber-300 bg-amber-50/80'
                    }`}
                  >
                    <div className="flex flex-wrap items-center justify-between gap-2">
                      <div className="flex min-w-0 items-center gap-2.5">
                        <Mail
                          className={`h-4 w-4 shrink-0 ${
                            !emailCheckEligible
                              ? 'text-gray-400'
                              : emailPrimaryFree
                                ? 'text-[#327864]'
                                : 'text-amber-600'
                          }`}
                        />
                        <div className="min-w-0">
                          <div className="flex flex-wrap items-center gap-2">
                            <span className="text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                              Live KEITH Email Check
                            </span>
                            {emailCheckEligible && !aliasChecking && aliasResult && (
                              emailPrimaryFree ? (
                                <span
                                  data-testid="hr-email-status-green"
                                  className="inline-flex items-center gap-1 rounded-full bg-[#327864] px-2.5 py-0.5 text-[11px] font-bold text-white"
                                >
                                  <CircleCheck className="h-3 w-3" />
                                  Yes — {aliasResult.primaryEmail} is available
                                </span>
                              ) : (
                                <span
                                  data-testid="hr-email-status-amber"
                                  className="inline-flex items-center gap-1 rounded-full bg-amber-500 px-2.5 py-0.5 text-[11px] font-bold text-white"
                                >
                                  <ShieldAlert className="h-3 w-3" />
                                  Fallback Assigned
                                </span>
                              )
                            )}
                            {aliasChecking && (
                              <span className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2.5 py-0.5 text-[11px] font-semibold text-[#536E83]">
                                <LoaderCircle className="h-3 w-3 animate-spin" /> Checking AD &amp; pending queue…
                              </span>
                            )}
                          </div>

                          {!emailCheckEligible ? (
                            <p className="mt-0.5 text-xs text-gray-500">
                              Enter at least 2 characters for First and Last Name to check live <code>@keithteam.com</code> availability.
                            </p>
                          ) : !aliasChecking && aliasResult ? (
                            emailPrimaryFree ? (
                              <p className="mt-1 font-mono text-xs font-bold text-[#327864]">
                                Reserved Email: {aliasResult.effectiveEmail}
                              </p>
                            ) : (
                              <p className="mt-1 text-xs font-semibold text-amber-900">
                                {emailFallbackMessage}
                              </p>
                            )
                          ) : null}
                        </div>
                      </div>

                      {emailCheckEligible && (
                        <button
                          type="button"
                          onClick={() => void runLiveEmailCheck(form.firstName, form.middleName, form.lastName)}
                          disabled={aliasChecking}
                          title="Re-check email availability against Active Directory and pending requests"
                          data-testid="hr-email-recheck-btn"
                          className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-2.5 py-1.5 text-[11px] font-semibold text-[#4C4256] hover:bg-gray-50 disabled:opacity-60"
                        >
                          <RefreshCw className={`h-3.5 w-3.5 ${aliasChecking ? 'animate-spin' : ''}`} />
                          Re-Check
                        </button>
                      )}
                    </div>
                  </div>

                  {/* Step 1 — Employment Type & HR Orientation */}
                  <div className="space-y-3 rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
                    <div>
                      <label className="mb-1.5 flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                        <Briefcase className="h-3.5 w-3.5 text-[#327864]" />
                        Employment Type <span className="text-[#FC8473]">*</span>
                      </label>
                      <div className="flex flex-wrap gap-1.5" role="radiogroup" aria-label="Employment Type">
                        {EMPLOYMENT_TYPE_OPTIONS.map((empType) => {
                          const active = form.employmentType === empType;
                          return (
                            <button
                              key={empType}
                              type="button"
                              role="radio"
                              aria-checked={active}
                              onClick={() => setForm((p) => ({ ...p, employmentType: empType }))}
                              className={`rounded-full border px-3 py-1 text-xs font-semibold transition ${
                                active
                                  ? 'border-[#327864] bg-[#327864] text-white shadow-xs'
                                  : 'border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]'
                              }`}
                            >
                              {empType}
                            </button>
                          );
                        })}
                      </div>
                    </div>

                    <div className="grid grid-cols-1 gap-3 border-t border-gray-200/70 pt-2.5 md:grid-cols-[auto_minmax(0,1fr)] md:items-end">
                      <div>
                        <label className="mb-1 flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                          <Video className="h-3.5 w-3.5 text-[#536E83]" />
                          HR Orientation
                        </label>
                        <div className="inline-flex rounded-xl bg-gray-200/80 p-0.5" role="radiogroup" aria-label="HR Orientation">
                          {ORIENTATION_MODE_OPTIONS.map((mode) => {
                            const active = form.orientationMode === mode;
                            return (
                              <button
                                key={mode}
                                type="button"
                                role="radio"
                                aria-checked={active}
                                onClick={() => setForm((p) => ({ ...p, orientationMode: mode }))}
                                className={`rounded-lg px-3.5 py-1 text-xs font-bold transition ${
                                  active
                                    ? mode === 'Virtual'
                                      ? 'bg-[#536E83] text-white shadow-xs'
                                      : 'bg-[#327864] text-white shadow-xs'
                                    : 'text-gray-600 hover:text-[#4C4256]'
                                }`}
                              >
                                {mode}
                              </button>
                            );
                          })}
                        </div>
                      </div>

                      <div>
                        <label
                          htmlFor={`${uid}-transition-notes`}
                          className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]"
                        >
                          Orientation / Transition Note{' '}
                          <span className="font-normal normal-case text-gray-400">(optional)</span>
                        </label>
                        <input
                          id={`${uid}-transition-notes`}
                          type="text"
                          value={form.transitionNotes}
                          onChange={(e) => setForm((p) => ({ ...p, transitionNotes: e.target.value }))}
                          placeholder="e.g. Intern transitioning to FT position — will attend virtual HR orientation"
                          className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                        />
                      </div>
                    </div>
                  </div>

              <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                <div>
                  <div className="mb-1 flex flex-wrap items-center justify-between gap-2">
                    <label htmlFor={`${uid}-title`} className="text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                      Professional Title <span className="text-[#FC8473]">*</span>
                    </label>
                    <span className="rounded-full bg-[#A0DDCF]/40 px-2 py-0.5 text-[10.5px] font-semibold text-[#24584a]">
                      Don&apos;t include title level
                    </span>
                  </div>
                  <input
                    id={`${uid}-title`}
                    type="text"
                    value={form.professionalTitle}
                    onChange={(e) => setForm((p) => ({ ...p, professionalTitle: e.target.value }))}
                    placeholder="e.g. Project Engineer (omit I / II / III)"
                    className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                  />
                </div>

                <div>
                  <div className="mb-1 flex items-center justify-between gap-2">
                    <label htmlFor={`${uid}-start`} className="text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                      Starting Date <span className="text-[#FC8473]">*</span>
                    </label>
                    {urgentStart && (
                      <span className="rounded-full bg-[#FC8473] px-2 py-0.5 text-[10px] font-bold text-white">
                        Starting within 48 hours
                      </span>
                    )}
                  </div>
                  <div className="relative">
                    <Calendar className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                    <input
                      id={`${uid}-start`}
                      type="date"
                      value={form.startDate}
                      onChange={(e) => setForm((p) => ({ ...p, startDate: e.target.value }))}
                      className="w-full rounded-lg border border-gray-300 bg-white py-1.5 pl-9 pr-3 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                    />
                  </div>
                </div>
              </div>

              {/* Licenses / Certifications Acronym */}
              <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-3">
                <label className="mb-1.5 flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                  <Award className="h-3.5 w-3.5 text-[#327864]" />
                  Licenses / Certifications Acronym
                </label>
                <div className="flex flex-wrap items-center gap-1.5">
                  {CERTIFICATION_ACRONYMS.map((acronym) => {
                    const active = form.certifications.includes(acronym);
                    return (
                      <button
                        key={acronym}
                        type="button"
                        onClick={() => toggleCert(acronym)}
                        className={`rounded-full px-3 py-1 text-xs font-bold transition ${
                          active
                            ? 'bg-[#327864] text-white shadow-sm'
                            : 'border border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]'
                        }`}
                      >
                        {active && <Check className="mr-1 inline h-3 w-3" />}
                        {acronym}
                      </button>
                    );
                  })}
                  <input
                    type="text"
                    value={form.certificationCustomText}
                    onChange={(e) => setForm((p) => ({ ...p, certificationCustomText: e.target.value }))}
                    placeholder="Other acronyms (e.g. AICP, PMP)…"
                    className="min-w-[200px] flex-1 rounded-lg border border-gray-300 bg-white px-3 py-1 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  />
                </div>
              </div>

              <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                <div>
                  <label htmlFor={`${uid}-dept`} className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]">
                    Department <span className="text-[#FC8473]">*</span>
                  </label>
                  <select
                    id={`${uid}-dept`}
                    value={form.department}
                    onChange={(e) => setForm((p) => ({ ...p, department: e.target.value }))}
                    className="w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                  >
                    {PORTAL_DEPARTMENTS.map((dept) => (
                      <option key={dept} value={dept}>
                        {dept}
                      </option>
                    ))}
                  </select>
                </div>

                {/* Supervisor searchable dropdown */}
                <div>
                  <label htmlFor={`${uid}-sup`} className="mb-1.5 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    Supervisor <span className="text-[#FC8473]">*</span>
                  </label>
                  <div className="relative">
                    <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                    <input
                      id={`${uid}-sup`}
                      type="text"
                      value={
                        supOpen
                          ? supQuery
                          : form.supervisorIsOther
                            ? 'Other'
                            : form.supervisorName
                      }
                      onFocus={() => setSupOpen(true)}
                      onBlur={() => setTimeout(() => setSupOpen(false), 180)}
                      onChange={(e) => {
                        setSupQuery(e.target.value);
                        setSupOpen(true);
                      }}
                      placeholder="Search KEITH supervisors & employees…"
                      className="w-full rounded-lg border border-gray-300 bg-white py-2.5 pl-9 pr-9 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                    />
                    {(form.supervisorName || form.supervisorIsOther) && !supOpen && (
                      <button
                        type="button"
                        onClick={() => {
                          setForm((p) => ({
                            ...p,
                            supervisorName: '',
                            supervisorAlias: '',
                            supervisorEmail: '',
                            supervisorIsOther: false,
                            supervisorOtherText: '',
                          }));
                          setSupQuery('');
                        }}
                        aria-label="Clear supervisor"
                        className="absolute right-2.5 top-1/2 -translate-y-1/2 rounded p-0.5 text-gray-400 hover:bg-gray-100"
                      >
                        <X className="h-4 w-4" />
                      </button>
                    )}

                    {supOpen && (
                      <ul className="absolute z-30 mt-1 max-h-60 w-full overflow-auto rounded-lg border border-gray-200 bg-white py-1 text-xs shadow-lg">
                        {filteredSupervisors.map((s) => (
                          <li
                            key={s.key}
                            onMouseDown={(e) => e.preventDefault()}
                            onClick={() => {
                              setForm((p) => ({
                                ...p,
                                supervisorName: s.displayName,
                                supervisorAlias: s.alias,
                                supervisorEmail: s.email,
                                supervisorIsOther: false,
                                supervisorOtherText: '',
                              }));
                              setSupQuery('');
                              setSupOpen(false);
                            }}
                            className="flex cursor-pointer items-center justify-between gap-2 px-3 py-2 hover:bg-[#A0DDCF]/25"
                          >
                            <span>
                              <strong className="text-[#1f1b24]">{s.displayName}</strong>
                              {(s.title || s.department) && (
                                <span className="ml-1.5 text-gray-500">
                                  · {[s.title, s.department].filter(Boolean).join(' · ')}
                                </span>
                              )}
                            </span>
                            {s.isPrioritized && (
                              <span className="rounded bg-[#A0DDCF]/40 px-1.5 py-0.5 text-[10px] font-semibold text-[#24584a]">
                                Lead
                              </span>
                            )}
                          </li>
                        ))}
                        <li
                          onMouseDown={(e) => e.preventDefault()}
                          onClick={() => {
                            setForm((p) => ({
                              ...p,
                              supervisorName: 'Other',
                              supervisorAlias: '',
                              supervisorEmail: '',
                              supervisorIsOther: true,
                            }));
                            setSupQuery('');
                            setSupOpen(false);
                          }}
                          className="cursor-pointer border-t border-gray-100 px-3 py-2 font-semibold text-[#4C4256] hover:bg-gray-50"
                        >
                          Other (Enter custom supervisor name)
                        </li>
                      </ul>
                    )}
                  </div>
                  {form.supervisorIsOther && (
                    <input
                      type="text"
                      value={form.supervisorOtherText}
                      onChange={(e) => setForm((p) => ({ ...p, supervisorOtherText: e.target.value }))}
                      placeholder="Enter supervisor full name…"
                      className="mt-2 w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                    />
                  )}
                </div>
              </div>
            </div>
          )}

          {/* ==================== STEP 2: LOCATION & FIELD CREW ==================== */}
          {step === 2 && (
            <div className="space-y-3.5" data-testid="hr-step-2">
              <div className="border-b border-gray-100 pb-2">
                <h3 className="text-sm font-bold text-[#4C4256]">Step 2 — Location &amp; Field Crew</h3>
                <p className="text-[11px] text-gray-500">Select primary work location and confirm whether this employee is joining a field survey/inspection crew.</p>
              </div>

              <div>
                <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                  Location <span className="text-[#FC8473]">*</span>
                </label>
                <div className="grid grid-cols-2 gap-2.5 sm:grid-cols-4">
                  {PORTAL_LOCATIONS.map((loc) => {
                    const active = form.location === loc;
                    return (
                      <button
                        key={loc}
                        type="button"
                        onClick={() =>
                          setForm((p) => ({
                            ...p,
                            location: loc,
                            locationOtherText: loc === 'Other' ? p.locationOtherText : '',
                            remoteLocation: loc === 'Remote' || loc === 'Other' ? p.remoteLocation : '',
                            remoteLocationOtherText: loc === 'Remote' || loc === 'Other' ? p.remoteLocationOtherText : '',
                          }))
                        }
                        className={`rounded-xl border px-3.5 py-2.5 text-left text-xs font-semibold transition ${
                          active
                            ? 'border-[#327864] bg-[#327864] text-white shadow-sm'
                            : 'border-gray-200 bg-white text-[#4C4256] hover:border-[#327864]/60'
                        }`}
                      >
                        {loc}
                      </button>
                    );
                  })}
                </div>
                {form.location === 'Other' && (
                  <input
                    type="text"
                    value={form.locationOtherText}
                    onChange={(e) => setForm((p) => ({ ...p, locationOtherText: e.target.value }))}
                    placeholder="Specify location name…"
                    className="mt-3 w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-96"
                  />
                )}
              </div>

              {showRemoteSubLocation && (
                <div className="rounded-xl border border-[#536E83]/30 bg-[#536E83]/5 p-4" data-testid="remote-location-box">
                  <label htmlFor={`${uid}-remote-loc`} className="mb-1.5 block text-xs font-semibold uppercase tracking-wide text-[#536E83]">
                    Specify Remote Location <span className="text-[#FC8473]">*</span>
                  </label>
                  <select
                    id={`${uid}-remote-loc`}
                    value={form.remoteLocation}
                    onChange={(e) => setForm((p) => ({ ...p, remoteLocation: e.target.value }))}
                    className="w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-96"
                  >
                    <option value="">— Select remote assignment site —</option>
                    {PORTAL_REMOTE_LOCATIONS.map((rl) => (
                      <option key={rl} value={rl}>
                        {rl}
                      </option>
                    ))}
                  </select>
                  {form.remoteLocation === 'Other' && (
                    <input
                      type="text"
                      value={form.remoteLocationOtherText}
                      onChange={(e) => setForm((p) => ({ ...p, remoteLocationOtherText: e.target.value }))}
                      placeholder="Specify remote site name…"
                      className="mt-2.5 w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-96"
                    />
                  )}
                </div>
              )}

              {/* Field Crew */}
              <div className="border-t border-gray-100 pt-4">
                <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                  Field Crew <span className="text-[#FC8473]">*</span>
                </label>
                <div className="inline-flex rounded-xl bg-gray-100 p-1">
                  {(['No', 'Yes'] as const).map((choice) => {
                    const active = form.fieldCrew === choice;
                    return (
                      <button
                        key={choice}
                        type="button"
                        onClick={() =>
                          setForm((p) => ({
                            ...p,
                            fieldCrew: choice,
                            personalEmail: choice === 'Yes' ? p.personalEmail : '',
                          }))
                        }
                        className={`rounded-lg px-6 py-2 text-sm font-semibold transition ${
                          active ? 'bg-[#327864] text-white shadow-sm' : 'text-gray-600 hover:text-[#4C4256]'
                        }`}
                      >
                        {choice}
                      </button>
                    );
                  })}
                </div>
              </div>

              {showPersonalEmail && (
                <div className="rounded-xl border border-[#327864]/30 bg-[#327864]/5 p-4" data-testid="personal-email-box">
                  <label htmlFor={`${uid}-pemail`} className="mb-1.5 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-[#327864]">
                    <Mail className="h-4 w-4" />
                    Personal Email Address <span className="text-[#FC8473]">*</span>
                  </label>
                  <input
                    id={`${uid}-pemail`}
                    type="email"
                    value={form.personalEmail}
                    onChange={(e) => setForm((p) => ({ ...p, personalEmail: e.target.value }))}
                    placeholder="e.g. employee.personal@gmail.com"
                    className="w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-96"
                  />
                  <p className="mt-1 text-xs text-gray-500">Required when Field Crew is Yes so field communications can be coordinated.</p>
                </div>
              )}
            </div>
          )}

          {/* ==================== STEP 3: BUILDING ACCESS, EQUIPMENT & MOBILE ==================== */}
          {step === 3 && (
            <div className="space-y-3.5" data-testid="hr-step-3">
              <div className="border-b border-gray-100 pb-2">
                <h3 className="text-sm font-bold text-[#4C4256]">Step 3 — Building Access, Equipment &amp; Mobile</h3>
                <p className="text-[11px] text-gray-500">Indicate badge/fob needs, office keys, hardware provisioning, and mobile app installation.</p>
              </div>

              <div className="grid grid-cols-1 gap-5 sm:grid-cols-2">
                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">Office Fob</label>
                  <div className="inline-flex rounded-xl bg-gray-100 p-1">
                    {OFFICE_FOB_OPTIONS.map((opt) => (
                      <button
                        key={opt}
                        type="button"
                        onClick={() => setForm((p) => ({ ...p, officeFob: opt }))}
                        className={`rounded-lg px-4 py-2 text-xs font-semibold transition ${
                          form.officeFob === opt ? 'bg-[#327864] text-white shadow-sm' : 'text-gray-600 hover:text-[#4C4256]'
                        }`}
                      >
                        {opt}
                      </button>
                    ))}
                  </div>
                </div>

                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">Office Keys (Multi-Select)</label>
                  <div className="flex flex-wrap gap-2">
                    {OFFICE_KEY_OPTIONS.map((keyOpt) => {
                      const checked = form.officeKeys.includes(keyOpt);
                      return (
                        <button
                          key={keyOpt}
                          type="button"
                          onClick={() => toggleOfficeKey(keyOpt)}
                          className={`inline-flex items-center gap-1.5 rounded-lg border px-3 py-1.5 text-xs font-semibold transition ${
                            checked
                              ? 'border-[#327864] bg-[#A0DDCF]/35 text-[#1f1b24]'
                              : 'border-gray-200 bg-white text-gray-600 hover:border-gray-300'
                          }`}
                        >
                          {checked && <Check className="h-3.5 w-3.5 text-[#327864]" />}
                          {keyOpt}
                        </button>
                      );
                    })}
                  </div>
                  {form.officeKeys.includes('Other') && (
                    <input
                      type="text"
                      value={form.officeKeysOtherText}
                      onChange={(e) => setForm((p) => ({ ...p, officeKeysOtherText: e.target.value }))}
                      placeholder="Specify office key details…"
                      className="mt-2 w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                    />
                  )}
                </div>
              </div>

              <div className="grid grid-cols-1 gap-5 sm:grid-cols-2 border-t border-gray-100 pt-4">
                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    Will KEITH Provide a Computer?
                  </label>
                  <div className="inline-flex rounded-xl bg-gray-100 p-1">
                    {HARDWARE_PROVIDE_OPTIONS.map((opt) => (
                      <button
                        key={opt}
                        type="button"
                        onClick={() =>
                          setForm((p) =>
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
                        className={`rounded-lg px-4 py-2 text-xs font-semibold transition ${
                          form.provideComputer === opt ? 'bg-[#327864] text-white shadow-sm' : 'text-gray-600 hover:text-[#4C4256]'
                        }`}
                      >
                        {opt}
                      </button>
                    ))}
                  </div>
                  {form.provideComputer === 'No' && (
                    <p className="mt-2 rounded-lg border border-[#327864]/30 bg-[#327864]/10 px-2.5 py-1.5 text-[11px] font-medium text-[#1f1b24]">
                      <strong className="text-[#327864]">Cloud-Only M365 Mode:</strong> Mobile/web user — no Windows AD account, no Duo MFA, Remote Workstation locked to No, and auto-excluded from KnowBe4.
                    </p>
                  )}
                  {form.provideComputer === 'Other' && (
                    <input
                      type="text"
                      value={form.provideComputerOtherText}
                      onChange={(e) => setForm((p) => ({ ...p, provideComputerOtherText: e.target.value }))}
                      placeholder="Specify computer details…"
                      className="mt-2 w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                    />
                  )}
                </div>

                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    Will KEITH Provide a Remote Workstation? <span className="font-normal normal-case text-gray-400">(Dock / Monitors)</span>
                  </label>
                  <div className={`inline-flex rounded-xl bg-gray-100 p-1 ${form.provideComputer === 'No' ? 'opacity-60' : ''}`}>
                    {HARDWARE_PROVIDE_OPTIONS.map((opt) => (
                      <button
                        key={opt}
                        type="button"
                        disabled={form.provideComputer === 'No'}
                        onClick={() => setForm((p) => ({ ...p, provideRemoteWorkstation: opt }))}
                        className={`rounded-lg px-4 py-2 text-xs font-semibold transition ${
                          form.provideRemoteWorkstation === opt ? 'bg-[#327864] text-white shadow-sm' : 'text-gray-600 hover:text-[#4C4256]'
                        } ${form.provideComputer === 'No' ? 'cursor-not-allowed' : ''}`}
                      >
                        {opt}
                      </button>
                    ))}
                  </div>
                  {form.provideComputer === 'No' && (
                    <p className="mt-1.5 text-[11px] text-gray-500">
                      Locked to <strong>No</strong> because no KEITH computer is being provided.
                    </p>
                  )}
                  {form.provideRemoteWorkstation === 'Other' && (
                    <input
                      type="text"
                      value={form.provideRemoteWorkstationOtherText}
                      onChange={(e) => setForm((p) => ({ ...p, provideRemoteWorkstationOtherText: e.target.value }))}
                      placeholder="Specify remote workstation details…"
                      className="mt-2 w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                    />
                  )}
                </div>
              </div>

              {showShippingAddress && (
                <div className="rounded-xl border border-[#536E83]/30 bg-[#536E83]/5 p-4" data-testid="shipping-address-box">
                  <label htmlFor={`${uid}-ship`} className="mb-1.5 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-[#536E83]">
                    <HardDrive className="h-4 w-4" />
                    Shipping Address (if shipping PC or Remote Workstation)
                  </label>
                  <textarea
                    id={`${uid}-ship`}
                    rows={2}
                    value={form.shippingAddress}
                    onChange={(e) => setForm((p) => ({ ...p, shippingAddress: e.target.value }))}
                    placeholder="Street address, Suite/Apt, City, State, ZIP (or leave blank if picking up at office)…"
                    className="w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  />
                </div>
              )}

              <div className="grid grid-cols-1 gap-5 sm:grid-cols-2 border-t border-gray-100 pt-4">
                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    Other Equipment Assigned
                  </label>
                  <div className="flex flex-wrap gap-2">
                    {OTHER_EQUIPMENT_OPTIONS.map((item) => {
                      const checked = form.otherEquipment.includes(item);
                      return (
                        <button
                          key={item}
                          type="button"
                          onClick={() => toggleOtherEquipment(item)}
                          className={`inline-flex items-center gap-1.5 rounded-lg border px-3 py-1.5 text-xs font-semibold transition ${
                            checked
                              ? 'border-[#327864] bg-[#A0DDCF]/35 text-[#1f1b24]'
                              : 'border-gray-200 bg-white text-gray-600 hover:border-gray-300'
                          }`}
                        >
                          {checked && <Check className="h-3.5 w-3.5 text-[#327864]" />}
                          {item}
                        </button>
                      );
                    })}
                  </div>
                  {form.otherEquipment.includes('Other') && (
                    <input
                      type="text"
                      value={form.otherEquipmentText}
                      onChange={(e) => setForm((p) => ({ ...p, otherEquipmentText: e.target.value }))}
                      placeholder="Specify additional equipment…"
                      className="mt-2 w-full rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs focus:border-[#327864] focus:outline-none"
                    />
                  )}
                </div>

                <div>
                  <label className="mb-2 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    Install Outlook, Teams and Deltek on a personal phone?
                  </label>
                  <div className="inline-flex rounded-xl bg-gray-100 p-1">
                    {(['No', 'Yes'] as const).map((choice) => (
                      <button
                        key={choice}
                        type="button"
                        onClick={() => setForm((p) => ({ ...p, installMobileApps: choice }))}
                        className={`rounded-lg px-5 py-2 text-xs font-semibold transition ${
                          form.installMobileApps === choice ? 'bg-[#327864] text-white shadow-sm' : 'text-gray-600 hover:text-[#4C4256]'
                        }`}
                      >
                        {choice}
                      </button>
                    ))}
                  </div>
                </div>
              </div>

              {(requestedMobileItems.length > 0 || personalAppsRequested) && (
                <div
                  data-testid="step3-mobile-it-alert"
                  className="flex items-start gap-2.5 rounded-xl border border-[#536E83]/35 bg-[#536E83]/[0.07] px-4 py-3 text-xs text-[#1f1b24]"
                >
                  <Smartphone className="mt-0.5 h-4 w-4 shrink-0 text-[#536E83]" />
                  <div className="space-y-1">
                    <p className="font-bold text-[#4C4256]">
                      Automatic IT Mobile &amp; Software Alert Enabled
                    </p>
                    <p className="text-gray-600">
                      KEITH IT will be alerted automatically in Teams and the IT Queue
                      {requestedMobileItems.length > 0 && (
                        <>
                          {' '}
                          for <strong>{requestedMobileItems.join(', ')}</strong> (IT Part 2 will capture Phone Number,
                          SIM, IMEI, Manufacturer, and Model)
                        </>
                      )}
                      {requestedMobileItems.length > 0 && personalAppsRequested ? ' and ' : ' '}
                      {personalAppsRequested && (
                        <>
                          to install <strong>Outlook, Teams &amp; Deltek</strong> on the employee&apos;s personal phone
                        </>
                      )}
                      .
                    </p>
                  </div>
                </div>
              )}
            </div>
          )}

          {/* ==================== STEP 4: GROUPS, TRAINING & NOTES ==================== */}
          {step === 4 && (
            <div className="space-y-3.5" data-testid="hr-step-4">
              <div className="border-b border-gray-100 pb-2">
                <h3 className="text-sm font-bold text-[#4C4256]">Step 4 — Email Groups, Distribution Lists, Training &amp; Notes</h3>
                <p className="text-[11px] text-gray-500">Suggested office and department groups are pre-selected. Adjust as needed before submitting to IT.</p>
              </div>

              {/* Strictly 20 M365 Groups + Other */}
              <div>
                <div className="mb-2 flex items-center justify-between gap-2">
                  <label className="flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                    <Building2 className="h-4 w-4 text-[#327864]" />
                    Microsoft 365 Groups
                  </label>
                  <span className="rounded-full bg-[#A0DDCF]/40 px-2.5 py-0.5 text-[11px] font-semibold text-[#24584a]">
                    {form.m365Groups.length} selected
                  </span>
                </div>
                <div className="flex flex-wrap gap-2">
                  {ONBOARD_M365_GROUPS.map((group) => {
                    const active = form.m365Groups.includes(group);
                    return (
                      <button
                        key={group}
                        type="button"
                        onClick={() => toggleM365Group(group)}
                        className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                          active
                            ? 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24] shadow-xs'
                            : 'border-gray-200 bg-white text-[#4C4256] hover:border-[#327864]'
                        }`}
                      >
                        {active && <Check className="h-3.5 w-3.5 text-[#327864]" />}
                        {group}
                      </button>
                    );
                  })}
                  <button
                    type="button"
                    onClick={() => {
                      setGroupsTouched(true);
                      setOtherGroupChecked((v) => !v);
                    }}
                    className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                      otherGroupChecked
                        ? 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24]'
                        : 'border-dashed border-gray-300 bg-white text-[#4C4256] hover:border-[#327864]'
                    }`}
                  >
                    {otherGroupChecked && <Check className="h-3.5 w-3.5 text-[#327864]" />}
                    Other
                  </button>
                </div>
                {otherGroupChecked && (
                  <input
                    type="text"
                    value={form.m365GroupOtherText}
                    onChange={(e) => setForm((p) => ({ ...p, m365GroupOtherText: e.target.value }))}
                    placeholder="Specify other Microsoft 365 Group…"
                    className="mt-2.5 w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-96"
                  />
                )}
              </div>

              {/* Strictly 5 Distribution Lists */}
              <div className="border-t border-gray-100 pt-4">
                <label className="mb-2 flex items-center gap-1.5 text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                  <Sparkles className="h-4 w-4 text-[#327864]" />
                  Distribution Lists
                </label>
                <div className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  {ONBOARD_DISTRIBUTION_LISTS.map((dl) => {
                    const active = form.distributionLists.includes(dl);
                    return (
                      <label
                        key={dl}
                        className={`flex cursor-pointer items-center gap-2.5 rounded-xl border px-3.5 py-2.5 text-xs font-semibold transition ${
                          active
                            ? 'border-[#327864] bg-[#A0DDCF]/30 text-[#1f1b24]'
                            : 'border-gray-200 bg-white text-[#4C4256] hover:border-gray-300'
                        }`}
                      >
                        <input
                          type="checkbox"
                          checked={active}
                          onChange={() => toggleDistributionList(dl)}
                          className="h-4 w-4 rounded border-gray-300 accent-[#327864]"
                        />
                        <span>{dl}</span>
                      </label>
                    );
                  })}
                </div>
              </div>

              {/* Network Drive Access (Optional) */}
              <div className="rounded-xl border border-gray-200 bg-white p-4 space-y-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <div className="flex items-center gap-2">
                    <HardDrive className="h-4 w-4 text-[#327864]" />
                    <span className="text-xs font-bold uppercase tracking-wide text-[#4C4256]">
                      Network Drive Access (Optional)
                    </span>
                  </div>
                  <label className="inline-flex cursor-pointer items-center gap-2 rounded-lg border border-gray-200 bg-[#F8FAFC] px-2.5 py-1 text-xs font-semibold text-[#4C4256]">
                    <input
                      type="checkbox"
                      checked={Boolean(form.noAdditionalDriveAccess)}
                      onChange={(e) => {
                        const checked = e.target.checked;
                        setForm((p) => ({
                          ...p,
                          noAdditionalDriveAccess: checked,
                          requestedDrives: checked ? [] : (p.requestedDrives ?? []),
                          restrictedDrivesConfirmed: checked ? false : Boolean(p.restrictedDrivesConfirmed),
                          driveAccessApprovalNote: checked ? '' : (p.driveAccessApprovalNote ?? ''),
                        }));
                      }}
                      className="h-3.5 w-3.5 rounded accent-[#327864]"
                    />
                    <span>No additional network drive access needed</span>
                  </label>
                </div>

                {form.provideComputer === 'No' && (
                  <p className="rounded-lg border border-slate-200 bg-slate-50 px-3 py-2 text-xs text-slate-600">
                    Note: Network drives apply to KEITH workstations / Active Directory accounts and are skipped for email-only (No Computer) hires.
                  </p>
                )}

                <div className={form.noAdditionalDriveAccess ? 'pointer-events-none opacity-45 space-y-3' : 'space-y-3'}>
                  <div>
                    <span className="mb-1.5 block text-[11px] font-semibold uppercase tracking-wide text-gray-500">
                      Standard Drives
                    </span>
                    <div className="flex flex-wrap gap-2">
                      {ONBOARD_DRIVE_ACCESS_OPTIONS.filter((d) => !d.approvalRequired).map((drv) => {
                        const on = (form.requestedDrives ?? []).includes(drv.adGroup);
                        return (
                          <button
                            key={drv.id}
                            type="button"
                            disabled={Boolean(form.noAdditionalDriveAccess)}
                            onClick={() =>
                              setForm((p) => {
                                const cur = p.requestedDrives ?? [];
                                return {
                                  ...p,
                                  noAdditionalDriveAccess: false,
                                  requestedDrives: on ? cur.filter((g) => g !== drv.adGroup) : [...cur, drv.adGroup],
                                };
                              })
                            }
                            className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                              on
                                ? 'border-[#327864] bg-[#A0DDCF] text-[#1f1b24]'
                                : 'border-gray-200 bg-white text-gray-700 hover:border-[#327864]/50'
                            }`}
                          >
                            {on && <Check className="h-3.5 w-3.5 text-[#327864]" />}
                            <span className="font-mono font-bold text-[#4C4256]">{drv.letter}</span>
                            <span>{drv.label}</span>
                          </button>
                        );
                      })}
                    </div>
                  </div>

                  <div>
                    <span className="mb-1.5 flex items-center gap-1.5 text-[11px] font-semibold uppercase tracking-wide text-amber-700">
                      <ShieldAlert className="h-3.5 w-3.5" />
                      Restricted / Approval-Required Drives
                    </span>
                    <div className="flex flex-wrap gap-2">
                      {ONBOARD_DRIVE_ACCESS_OPTIONS.filter((d) => d.approvalRequired).map((drv) => {
                        const on = (form.requestedDrives ?? []).includes(drv.adGroup);
                        return (
                          <button
                            key={drv.id}
                            type="button"
                            disabled={Boolean(form.noAdditionalDriveAccess)}
                            onClick={() =>
                              setForm((p) => {
                                const cur = p.requestedDrives ?? [];
                                const next = on ? cur.filter((g) => g !== drv.adGroup) : [...cur, drv.adGroup];
                                const stillRestricted = ONBOARD_DRIVE_ACCESS_OPTIONS.some(
                                  (o) => o.approvalRequired && next.includes(o.adGroup),
                                );
                                return {
                                  ...p,
                                  noAdditionalDriveAccess: false,
                                  requestedDrives: next,
                                  restrictedDrivesConfirmed: stillRestricted ? Boolean(p.restrictedDrivesConfirmed) : false,
                                };
                              })
                            }
                            className={`inline-flex items-center gap-1.5 rounded-full border px-3 py-1.5 text-xs font-semibold transition ${
                              on
                                ? 'border-amber-500 bg-amber-100 text-amber-950'
                                : 'border-amber-200 bg-amber-50/40 text-gray-700 hover:border-amber-400'
                            }`}
                          >
                            {on && <Check className="h-3.5 w-3.5 text-amber-700" />}
                            <span className="font-mono font-bold text-amber-900">{drv.letter}</span>
                            <span>{drv.label}</span>
                          </button>
                        );
                      })}
                    </div>
                  </div>

                  {!form.noAdditionalDriveAccess &&
                    ONBOARD_DRIVE_ACCESS_OPTIONS.some(
                      (d) => d.approvalRequired && (form.requestedDrives ?? []).includes(d.adGroup),
                    ) && (
                      <div className="rounded-lg border border-amber-300 bg-amber-50/80 p-3 space-y-2.5">
                        <div className="text-xs font-bold text-amber-900">
                          Restricted Drive Approval Confirmation Required
                        </div>
                        <ul className="list-disc pl-4 text-[11.5px] text-amber-900 space-y-0.5">
                          {ONBOARD_DRIVE_ACCESS_OPTIONS.filter(
                            (d) => d.approvalRequired && (form.requestedDrives ?? []).includes(d.adGroup),
                          ).map((d) => (
                            <li key={d.id}>
                              <strong>{d.letter} {d.label}:</strong> {d.approvalNote}
                            </li>
                          ))}
                        </ul>
                        <input
                          type="text"
                          value={form.driveAccessApprovalNote ?? ''}
                          onChange={(e) => setForm((p) => ({ ...p, driveAccessApprovalNote: e.target.value }))}
                          placeholder="Approver name or reference (e.g., Approved by Alex L / Nicole C)..."
                          className="w-full rounded-lg border border-amber-300 bg-white px-3 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                        />
                        <label className="flex cursor-pointer items-start gap-2 text-xs font-semibold text-amber-950">
                          <input
                            type="checkbox"
                            checked={Boolean(form.restrictedDrivesConfirmed)}
                            onChange={(e) => setForm((p) => ({ ...p, restrictedDrivesConfirmed: e.target.checked }))}
                            className="mt-0.5 h-4 w-4 rounded accent-[#327864]"
                          />
                          <span>I confirm leadership approval is in place (or requested for IT verification) for the restricted drive(s) selected above.</span>
                        </label>
                      </div>
                    )}
                </div>
              </div>
              {/* Security Awareness Training */}
              <div className="rounded-xl border border-gray-200 bg-[#F8FAFC] p-4">
                <label className={`flex items-center gap-3 text-sm font-semibold text-[#4C4256] ${form.provideComputer === 'No' ? 'cursor-not-allowed' : 'cursor-pointer'}`}>
                  <input
                    type="checkbox"
                    checked={form.provideComputer === 'No' ? true : form.excludeFromKnowBe4}
                    disabled={form.provideComputer === 'No'}
                    onChange={(e) => setForm((p) => ({ ...p, excludeFromKnowBe4: e.target.checked }))}
                    className="h-4 w-4 rounded border-gray-300 accent-[#327864]"
                  />
                  <span className="flex flex-wrap items-center gap-2">
                    <ShieldCheck className="h-4 w-4 text-[#327864]" />
                    Exclude from KnowBe4 Security Training
                    {form.provideComputer === 'No' && (
                      <span className="rounded-full bg-[#327864]/15 px-2.5 py-0.5 text-[11px] font-bold text-[#327864]">
                        Auto-excluded (No KEITH computer)
                      </span>
                    )}
                  </span>
                </label>
              </div>

              {/* Notes */}
              <div>
                <label htmlFor={`${uid}-notes`} className="mb-1.5 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]">
                  Notes
                </label>
                <textarea
                  id={`${uid}-notes`}
                  rows={3}
                  value={form.notes}
                  onChange={(e) => setForm((p) => ({ ...p, notes: e.target.value }))}
                  placeholder="Optional instructions, special software requests, or desk notes for IT…"
                  className="w-full rounded-lg border border-gray-300 bg-white px-3.5 py-2.5 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/20"
                />
              </div>
            </div>
          )}

          {/* Live Staged Submission Progress Banner (above footer) */}
          {submitProgress.state.phase !== 'idle' && (
            <div className="mt-4">
              <LiveSubmissionProgress
                state={submitProgress.state}
                stages={PART1_SUBMIT_STAGES}
                variant="card"
                isDryRun={dryRunActive}
                runningTitle={
                  dryRunActive ? 'Submitting Dry-Run Simulation…' : 'Submitting New Hire Request to KEITH IT…'
                }
                completedTitle="Completed"
                testId="hr-submit-live-progress"
              />
            </div>
          )}

          {/* Footer Navigation & Validation */}
          <div className="mt-4 flex flex-col gap-2.5 border-t border-gray-100 pt-3 sm:flex-row sm:items-center sm:justify-between">
            <div className="text-xs">
              {submitError ? (
                <span className="font-semibold text-red-600">{submitError}</span>
              ) : currentStepErrors.length > 0 ? (
                <span className="font-medium text-amber-700">{currentStepErrors[0]}</span>
              ) : (
                <span className="font-medium text-[#327864]">Step {step} of 4 complete</span>
              )}
            </div>

            <div className="flex items-center justify-end gap-2">
              {step > 1 && (
                <button
                  type="button"
                  onClick={() => setStep((s) => (s > 1 ? ((s - 1) as 1 | 2 | 3 | 4) : s))}
                  className="inline-flex items-center gap-1 rounded-lg border border-gray-300 bg-white px-4 py-2 text-sm font-semibold text-[#4C4256] hover:bg-gray-50"
                >
                  <ChevronLeft className="h-4 w-4" /> Back
                </button>
              )}

              {step < 4 ? (
                <button
                  type="button"
                  disabled={currentStepErrors.length > 0}
                  onClick={() => setStep((s) => (s < 4 ? ((s + 1) as 1 | 2 | 3 | 4) : s))}
                  className="inline-flex items-center gap-1 rounded-lg bg-[#327864] px-5 py-2 text-sm font-semibold text-white shadow-sm hover:bg-[#286352] disabled:cursor-not-allowed disabled:opacity-50"
                >
                  Continue <ChevronRight className="h-4 w-4" />
                </button>
              ) : (
                <button
                  type="button"
                  disabled={allErrors.length > 0 || submitting}
                  onClick={() => void handleSubmit()}
                  data-testid="hr-submit-request"
                  className={`inline-flex items-center gap-2 rounded-lg px-5 py-2 text-sm font-semibold text-white shadow-sm disabled:cursor-not-allowed disabled:opacity-50 ${
                    dryRunActive
                      ? 'bg-amber-600 hover:bg-amber-700'
                      : 'bg-[#327864] hover:bg-[#286352]'
                  }`}
                >
                  {submitting ? (
                    <>
                      <LoaderCircle className="h-4 w-4 animate-spin" />{' '}
                      {dryRunActive ? 'Submitting Dry-Run…' : 'Submitting to IT…'}
                    </>
                  ) : dryRunActive ? (
                    <>
                      <FlaskConical className="h-4 w-4" /> Submit Dry-Run Simulation
                    </>
                  ) : (
                    <>
                      <Send className="h-4 w-4" /> {isEditing ? 'Save Updated Request' : 'Submit to KEITH IT'}
                    </>
                  )}
                </button>
              )}
            </div>
          </div>
        </div>
          </div>

          {/* ==================== RIGHT COLUMN: STICKY LIVE REQUEST & EMAIL SUMMARY RAIL ==================== */}
          <aside
            data-testid="hr-summary-rail"
            className="space-y-4 xl:sticky xl:top-[76px] xl:self-start"
          >
            <div
              className={`overflow-hidden rounded-2xl border bg-white shadow-sm ${
                dryRunActive ? 'border-amber-300' : 'border-gray-200'
              }`}
            >
              <div className="bg-[#4C4256] px-5 py-3.5 text-white">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[10.5px] font-bold uppercase tracking-[0.12em] text-[#A0DDCF]">
                    Live Request Summary
                  </span>
                  {dryRunActive && (
                    <span className="inline-flex items-center gap-1 rounded-full bg-amber-400/20 px-2 py-0.5 text-[10px] font-bold text-amber-200 ring-1 ring-amber-400/40">
                      <FlaskConical className="h-3 w-3" /> DRY-RUN
                    </span>
                  )}
                </div>
                <h3 className="mt-1 truncate text-base font-bold text-white">
                  {fullName || 'New Hire'}
                </h3>
                <p className="truncate text-xs text-white/75">
                  {form.professionalTitle.trim() || 'Title pending'} · {form.department}
                </p>
              </div>

              {/* Reserved Email Mirror */}
              <div className="border-b border-gray-100 bg-[#F8FAFC] p-4">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[10.5px] font-bold uppercase tracking-wider text-gray-500">
                    Reserved KEITH Email
                  </span>
                  {emailCheckEligible && (
                    <button
                      type="button"
                      onClick={() => void runLiveEmailCheck(form.firstName, form.middleName, form.lastName)}
                      disabled={aliasChecking}
                      aria-label="Re-check email"
                      className="text-[11px] font-semibold text-[#536E83] hover:text-[#327864]"
                    >
                      <RefreshCw className={`h-3.5 w-3.5 ${aliasChecking ? 'animate-spin' : ''}`} />
                    </button>
                  )}
                </div>

                {!emailCheckEligible ? (
                  <p className="mt-1.5 text-xs italic text-gray-400">
                    Enter First &amp; Last Name (2+ chars)
                  </p>
                ) : aliasChecking ? (
                  <p className="mt-1.5 inline-flex items-center gap-1.5 text-xs font-medium text-[#536E83]">
                    <LoaderCircle className="h-3.5 w-3.5 animate-spin" /> Checking AD &amp; queue…
                  </p>
                ) : aliasResult ? (
                  <div className="mt-1.5 space-y-1.5">
                    <p className="break-all font-mono text-xs font-bold text-[#327864]">
                      {resolvedEmailDisplay}
                    </p>
                    {emailPrimaryFree ? (
                      <span className="inline-flex items-center gap-1 rounded-full bg-[#327864]/12 px-2 py-0.5 text-[10.5px] font-bold text-[#327864]">
                        <CircleCheck className="h-3 w-3" /> Primary available
                      </span>
                    ) : (
                      <div className="rounded-lg border border-amber-200 bg-amber-50 px-2.5 py-1.5 text-[11px] font-medium text-amber-900">
                        {emailFallbackMessage}
                      </div>
                    )}
                  </div>
                ) : null}
              </div>

              {/* Key Intake Metadata */}
              <dl className="divide-y divide-gray-100 px-4 py-2 text-xs">
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Employment</dt>
                  <dd className="text-right font-semibold text-[#4C4256]">{form.employmentType}</dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">HR Orientation</dt>
                  <dd className="text-right">
                    <span
                      className={`inline-flex rounded-full px-2 py-0.5 text-[10.5px] font-bold ${
                        form.orientationMode === 'Virtual'
                          ? 'bg-[#536E83]/15 text-[#536E83]'
                          : 'bg-[#A0DDCF]/50 text-[#1f1b24]'
                      }`}
                    >
                      {form.orientationMode}
                    </span>
                    {form.transitionNotes.trim() && (
                      <p className="mt-1 max-w-[190px] text-[11px] font-normal text-gray-500">
                        {form.transitionNotes.trim()}
                      </p>
                    )}
                  </dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Start Date</dt>
                  <dd className="text-right font-semibold text-[#1f1b24]">
                    {form.startDate || 'Not selected'}
                    {urgentStart && (
                      <span className="ml-1.5 rounded-full bg-[#FC8473] px-1.5 py-0.5 text-[9.5px] font-bold text-white">
                        &le;48h
                      </span>
                    )}
                  </dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Office</dt>
                  <dd className="text-right font-medium text-[#1f1b24]">
                    {resolveEffectiveLocation(form)}
                  </dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Supervisor</dt>
                  <dd className="text-right font-medium text-[#1f1b24]">
                    {form.supervisorIsOther
                      ? form.supervisorOtherText || 'Other'
                      : form.supervisorName || 'Not selected'}
                  </dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Hardware</dt>
                  <dd className="text-right font-medium text-[#1f1b24]">
                    <div>PC: {form.provideComputer} · Fob: {form.officeFob}</div>
                    {requestedMobileItems.length > 0 && (
                      <div className="mt-1">
                        <span className="inline-flex rounded-md bg-amber-100 px-2 py-0.5 text-[10.5px] font-bold text-amber-900">
                          Mobile: {requestedMobileItems.join(', ')}
                        </span>
                      </div>
                    )}
                    {personalAppsRequested && (
                      <div className="mt-1">
                        <span className="inline-flex rounded-md bg-[#536E83]/15 px-2 py-0.5 text-[10.5px] font-bold text-[#536E83]">
                          Personal Phone Apps: Outlook, Teams &amp; Deltek
                        </span>
                      </div>
                    )}
                  </dd>
                </div>
                <div className="flex items-start justify-between gap-2 py-2">
                  <dt className="text-gray-500">Groups &amp; DLs</dt>
                  <dd className="text-right font-medium text-[#1f1b24]">
                    {form.m365Groups.length} M365 · {form.distributionLists.length} DL · {form.noAdditionalDriveAccess ? 'No Extra Drives' : `${(form.requestedDrives ?? []).length} Drives`}
                  </dd>
                </div>
              </dl>

              {/* Completion Checklist & Pinned Action Footer */}
              <div
                data-testid="hr-summary-rail-actions"
                className="space-y-2.5 border-t border-gray-100 bg-[#F8FAFC] px-4 py-3 text-[11px]"
              >
                {submitProgress.state.phase !== 'idle' && (
                  <LiveSubmissionProgress
                    state={submitProgress.state}
                    stages={PART1_SUBMIT_STAGES}
                    variant="compact"
                    isDryRun={dryRunActive}
                    runningTitle={dryRunActive ? 'Submitting Dry-Run…' : 'Submitting to IT…'}
                    completedTitle="Completed"
                    testId="hr-rail-live-progress"
                  />
                )}
                <div className="flex items-center justify-between gap-2">
                  <span className="font-semibold text-[#4C4256]">Step {step} of 4</span>
                  <span
                    className={`truncate font-bold ${
                      submitError
                        ? 'text-red-600'
                        : step === 4
                          ? allErrors.length === 0
                            ? 'text-[#327864]'
                            : 'text-amber-700'
                          : currentStepErrors.length === 0
                            ? 'text-[#327864]'
                            : 'text-amber-700'
                    }`}
                  >
                    {submitError
                      ? 'Submission error'
                      : step === 4
                        ? allErrors.length === 0
                          ? 'Ready to Submit'
                          : `${allErrors.length} required left`
                        : currentStepErrors.length === 0
                          ? 'Step complete'
                          : `${currentStepErrors.length} required on Step ${step}`}
                  </span>
                </div>

                {(submitError || (step < 4 ? currentStepErrors[0] : allErrors[0])) && (
                  <p className={`text-[11px] leading-snug ${submitError ? 'font-semibold text-red-600' : 'text-amber-700'}`}>
                    {submitError || (step < 4 ? currentStepErrors[0] : allErrors[0])}
                  </p>
                )}

                <div className="flex items-center gap-2">
                  {step > 1 && (
                    <button
                      type="button"
                      onClick={() => setStep((s) => (s > 1 ? ((s - 1) as 1 | 2 | 3 | 4) : s))}
                      data-testid="rail-back-btn"
                      className="inline-flex items-center justify-center gap-1 rounded-lg border border-gray-300 bg-white px-3 py-2 text-xs font-semibold text-[#4C4256] transition hover:bg-gray-50"
                    >
                      <ChevronLeft className="h-3.5 w-3.5" /> Back
                    </button>
                  )}

                  {step < 4 ? (
                    <button
                      type="button"
                      disabled={currentStepErrors.length > 0}
                      onClick={() => setStep((s) => (s < 4 ? ((s + 1) as 1 | 2 | 3 | 4) : s))}
                      data-testid="rail-continue-btn"
                      className="inline-flex flex-1 items-center justify-center gap-1 rounded-lg bg-[#327864] px-3 py-2 text-xs font-bold text-white shadow-xs transition hover:bg-[#286352] disabled:cursor-not-allowed disabled:opacity-50"
                    >
                      Continue <ChevronRight className="h-3.5 w-3.5" />
                    </button>
                  ) : (
                    <button
                      type="button"
                      disabled={allErrors.length > 0 || submitting}
                      onClick={() => void handleSubmit()}
                      data-testid="rail-submit-btn"
                      className={`inline-flex flex-1 items-center justify-center gap-1.5 rounded-lg px-3 py-2 text-xs font-bold text-white shadow-xs transition disabled:cursor-not-allowed disabled:opacity-50 ${
                        dryRunActive ? 'bg-amber-600 hover:bg-amber-700' : 'bg-[#327864] hover:bg-[#286352]'
                      }`}
                    >
                      {submitting ? (
                        <>
                          <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                          {dryRunActive ? 'Submitting…' : 'Submitting…'}
                        </>
                      ) : dryRunActive ? (
                        <>
                          <FlaskConical className="h-3.5 w-3.5" /> Submit Dry-Run
                        </>
                      ) : (
                        <>
                          <Send className="h-3.5 w-3.5" /> {isEditing ? 'Save Request' : 'Submit to IT'}
                        </>
                      )}
                    </button>
                  )}
                </div>
              </div>
            </div>
          </aside>
        </div>
      </div>
    </div>
  );
}
