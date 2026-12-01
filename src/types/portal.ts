/**
 * portal.ts
 * ---------------------------------------------------------------------------
 * Official KEITH People & Access Portal types, Pantone palette tokens,
 * RBAC allowlists, and strict HR/IT form option definitions.
 * ---------------------------------------------------------------------------
 */

export const KEITH_PORTAL_CANONICAL_ORIGIN = 'https://keith-dc01:8765';

export const KEITH_PALETTE = {
  primaryGreen: '#327864',
  primaryGrey: '#4C4256',
  coral: '#FC8473',
  blue: '#536E83',
  turquoise: '#A0DDCF',
  canvas: '#F8FAFC',
} as const;

export type PortalRole = 'HR' | 'IT';

export type HrTabId = 'hr-new-hire' | 'hr-history' | 'profile-change' | 'temp-leave';
export type ItTabId = 'it-queue' | 'offboard' | 'no-mfa' | 'drive-access' | 'it-history' | 'hr-form';
export type PortalTabId = HrTabId | ItTabId;

export interface PortalUser {
  displayName: string;
  email: string;
  role: PortalRole;
  title?: string;
  initials: string;
  authMode: 'msal' | 'preview';
}

export const HR_ALLOWLIST: readonly string[] = [
  'nconnors@keithteam.com',
  'jwerthaiser@keithteam.com',
  'rmagee@keithteam.com',
];

export const IT_ADMIN_ALLOWLIST: readonly string[] = [
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'dbrown@keithteam.com',
  'it@keithteam.com',
];

export const PORTAL_PROFILES: Record<string, { displayName: string; role: PortalRole; title: string }> = {
  'denglish@keithteam.com': { displayName: 'Doyle English', role: 'IT', title: 'IT System Specialist' },
  'amorales@keithteam.com': { displayName: 'Alexis Morales', role: 'IT', title: 'Director of Technology' },
  'dbrown@keithteam.com': { displayName: "D'Angelo Brown", role: 'IT', title: 'IT Systems Administrator' },
  'it@keithteam.com': { displayName: 'KEITH IT Service Desk', role: 'IT', title: 'Shared IT Operations' },
  'nconnors@keithteam.com': { displayName: 'Nicole Connors', role: 'HR', title: 'Human Resources' },
  'jwerthaiser@keithteam.com': { displayName: 'Julia Werthaiser', role: 'HR', title: 'HR Manager' },
  'rmagee@keithteam.com': { displayName: 'Rori Magee', role: 'HR', title: 'Human Resources' },
};

export const PORTAL_DEPARTMENTS = [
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
] as const;

export const Q7_SUPERVISOR_NAMES: readonly string[] = [
  'Dodie Keith',
  'Alex Lazowick',
  'Paul Weinberg',
  'Elizabeth Underwood',
  'Lori Treviranus',
  'Michael Vonder Meulen',
  'Michael H. Meyers',
  'Greg Chavarria',
  'Eugene Khashper',
  'Christina Yero',
  'Geoffrey Campbell',
  'Alexis Morales',
  'Liza Dintelman',
  'Chuck Schramm',
  'Mark Mitchell',
  'Andrea Harper',
  'Tom Green',
  'Yazmin Bryant',
  'Kelli Schueler',
  'Nicole Connors',
  'Lisa Gentili',
  'Jonathan Weymouth',
  'Michael Heron',
  'Bryan Merritt',
  'Thomas Donahue',
  'Jorge Valle-Pellot',
  'Kerry Singh',
  'Kris Mory',
  'Victor H. Herrera',
  'William Arata',
];

export const CERTIFICATION_ACRONYMS = ['EI', 'PE', 'PSM', 'PLA'] as const;

export const PORTAL_LOCATIONS = [
  'Miami',
  'Corporate Office',
  'West Palm',
  'Port Saint Lucie',
  'Orlando',
  'Remote',
  'Other',
] as const;

export const PORTAL_REMOTE_LOCATIONS = [
  'Broward Courthouse',
  'Palm Beach County',
  'Martin County',
  'Miami Airport',
  'Fort Lauderdale Airport',
  'Home Office',
  'SBBC',
  'Other',
] as const;

export const OFFICE_FOB_OPTIONS = ['Yes', 'No', 'N/A'] as const;

export const OFFICE_KEY_OPTIONS = [
  'No Key',
  'Corporate Office',
  'Miami',
  'West Palm',
  'Port Saint Lucie',
  'Orlando',
  'Other',
] as const;

export const HARDWARE_PROVIDE_OPTIONS = ['Yes', 'No', 'Other'] as const;

export const OTHER_EQUIPMENT_OPTIONS = [
  'Not Applicable',
  'Phone',
  'Tablet',
  'Hot Spot',
  'Other',
] as const;

export const MOBILE_DEVICE_TYPES = ['Phone', 'Tablet', 'Hot Spot', 'Other'] as const;
export type MobileDeviceType = (typeof MOBILE_DEVICE_TYPES)[number];

export interface MobileDeviceAsset {
  id?: string;
  deviceType: MobileDeviceType;
  phoneNumber: string;
  simNumber: string;
  imei: string;
  manufacturer: string;
  model: string;
}

/** Strictly filtered 20 Microsoft 365 Groups selectable in HR Part 1 (+ Other). */
export const ONBOARD_M365_GROUPS = [
  'Miami Office',
  'Corporate Office',
  'Corporate Office Remote',
  'West Palm Office',
  'Port Saint Lucie',
  'Orlando Office',
  'Administration',
  'Accounting',
  'Marketing',
  'Human Resources',
  'Field-Inspectors',
  'Survey',
  'Engineering',
  'Planning',
  'Landscape Architecture',
  'SUE',
  'Transportation',
  'Directors',
  'Executive Team',
  'Utility Coordination',
] as const;

/** Strictly filtered 5 Distribution Lists selectable in Onboarding. */
export const ONBOARD_DISTRIBUTION_LISTS = [
  'Field Personal emails - All Staff',
  'Field Personal emails - Orlando',
  'Field Personal emails - Port. St. Lucie',
  'Field Personal emails - Pompano Beach',
  'Associates',
] as const;

export const KEITH_NO_MFA_GROUP_ID = '84a89bcb-0a34-43f8-abba-1bedd3429b7a';
export const KEITH_DQ_EMAIL = 'helpdesk@dynamicquest.com';

export const KEITH_ONBOARD_IT_CC: readonly string[] = [
  'IT@keithteam.com',
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'dbrown@keithteam.com',
];

export const KEITH_OFFBOARD_DQ_CC: readonly string[] = [
  'IT@keithteam.com',
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'nconnors@keithteam.com',
  'rmagee@keithteam.com',
  'jwerthaiser@keithteam.com',
];

export const EMPLOYMENT_TYPE_OPTIONS = [
  'Full-Time',
  'Part-Time',
  'Intern',
  'Intern Transitioning to Full-Time',
  'Contractor',
] as const;

export type EmploymentType = (typeof EMPLOYMENT_TYPE_OPTIONS)[number];

export const ORIENTATION_MODE_OPTIONS = ['In-Person', 'Virtual'] as const;
export type OrientationMode = (typeof ORIENTATION_MODE_OPTIONS)[number];

export type HardwareChoice = 'Yes' | 'No' | 'Other';
export type OfficeFobChoice = 'Yes' | 'No' | 'N/A';
export type YesNoChoice = 'Yes' | 'No';

export interface HrNewHireInput {
  firstName: string;
  middleName: string;
  lastName: string;
  professionalTitle: string;
  employmentType: EmploymentType;
  orientationMode: OrientationMode;
  transitionNotes: string;
  proposedEmail?: string;
  emailCollisionNote?: string;
  isPrimaryEmailAvailable?: boolean;
  certifications: string[];
  certificationCustomText: string;
  startDate: string;
  department: string;
  supervisorName: string;
  supervisorAlias: string;
  supervisorEmail: string;
  supervisorIsOther: boolean;
  supervisorOtherText: string;
  location: string;
  locationOtherText: string;
  remoteLocation: string;
  remoteLocationOtherText: string;
  fieldCrew: YesNoChoice;
  personalEmail: string;
  officeFob: OfficeFobChoice;
  officeKeys: string[];
  officeKeysOtherText: string;
  provideComputer: HardwareChoice;
  provideComputerOtherText: string;
  provideRemoteWorkstation: HardwareChoice;
  provideRemoteWorkstationOtherText: string;
  shippingAddress: string;
  otherEquipment: string[];
  otherEquipmentText: string;
  installMobileApps: YesNoChoice;
  m365Groups: string[];
  m365GroupOtherText: string;
  distributionLists: string[];
  excludeFromKnowBe4: boolean;
  requestedDrives?: string[];
  noAdditionalDriveAccess?: boolean;
  restrictedDrivesConfirmed?: boolean;
  itDriveApprovalConfirmed?: boolean;
  driveAccessApprovalNote?: string;
  notes: string;
}

export type OnboardLicenseTier = 'StandardAndPhone' | 'BusinessStandard' | 'BusinessBasic';

export interface ItPart2Input {
  alias: string;
  email: string;
  aliasFallbackUsed: boolean;
  aliasCollisionReason?: string;
  tempPassword: string;
  licenseBundle: OnboardLicenseTier;
  licenseOutOfStock: boolean;
  forceDqLicensePurchase: boolean;
  teamsPhoneNumber: string;
  cellPhone: string;
  targetOu: string;
  addToNoMfaGroup: boolean;
  executionMode: 'Immediate' | 'Scheduled';
  scheduledTime: string;
  includeAllSiteStaff: boolean;
  mobileDevices?: MobileDeviceAsset[];
  driveAccessGroups?: string[];
  noAdditionalDriveAccess?: boolean;
  driveAccessApprovalNote?: string;
}

export type SubmissionWorkflowType = 'Onboarding' | 'Offboarding' | 'ProfileChange' | 'TempLeave' | 'DriveAccess';
export type OnboardingSubmissionStatus =
  | 'SentForIT'
  | 'In Progress'
  | 'WaitingForLicense'
  | 'Completed'
  | 'CompletedWithWarnings';

export type ProvisioningJobState =
  | 'Running'
  | 'WaitingForLicense'
  | 'Completed'
  | 'CompletedWithWarnings'
  | 'Failed';

export type ProvisioningStepStatus =
  | 'pending'
  | 'running'
  | 'completed'
  | 'warning'
  | 'skipped'
  | 'failed';

export interface ProvisioningJobStep {
  key: string;
  label: string;
  status: ProvisioningStepStatus;
  detail: string;
}

export interface ProvisioningJobStatus {
  handoffId: string;
  employeeName?: string;
  assignedEmail?: string;
  licenseBundle?: string;
  state: ProvisioningJobState;
  currentStage: string;
  startedAt?: string;
  updatedAt?: string;
  completedAt?: string | null;
  steps: ProvisioningJobStep[];
  log: string[];
  transcriptTail?: string[];
}

export interface CalendarAttendeeEntry {
  email: string;
  name?: string;
  title?: string;
  source?: string;
}

export interface CalendarAttendeesResponse {
  ok: boolean;
  defaultRequired: CalendarAttendeeEntry[];
  dynamicOptional: CalendarAttendeeEntry[];
  graphCalendarPermissionReady: boolean;
  graphRoles: string[];
  adSynced?: boolean;
  graphTokenError?: string | null;
}

export type CalendarInviteStatus =
  | 'Created'
  | 'DryRunCreated'
  | 'DryRunSkipped'
  | 'Skipped'
  | 'PermissionRequired'
  | 'Failed';

export type CalendarRescheduleStatus =
  | 'Updated'
  | 'EventNotFound'
  | 'NoCalendarEvent'
  | 'Failed';

export interface StartDateHistoryEntry {
  oldDate: string;
  newDate: string;
  oldStartTime?: string;
  newStartTime?: string;
  reason?: string;
  changedBy: string;
  changedByEmail?: string;
  changedByRole?: PortalRole | string;
  changedAt: string;
  calendarUpdated: boolean;
}

export interface CalendarInviteInput {
  enabled: boolean;
  subject: string;
  date: string;
  startTime: string;
  endTime: string;
  location: string;
  notes: string;
  requiredAttendees: string[];
  optionalAttendees: string[];
  dryRunSendToSelf: boolean;
}

export interface PortalSubmissionRecord {
  handoffId: string;
  workflowType: SubmissionWorkflowType;
  isDryRun: boolean;
  createdAt: string;
  updatedAt: string;
  completedAt?: string;
  submittedByName: string;
  submittedByEmail: string;
  executedByName?: string;
  executedByEmail?: string;
  status: OnboardingSubmissionStatus | 'Completed' | 'Scheduled' | 'Failed';
  provisioningStatus?: ProvisioningJobState;
  dqEmailSent?: boolean;
  keithEngageStatus?: 'Added' | 'AlreadyMember' | 'SkippedNoLicense' | 'SkippedServiceAccount' | 'Warning' | string;
  keithEngageDetail?: string;
  employeeName: string;
  proposedEmail?: string;
  assignedEmail: string;
  emailCollisionNote?: string;
  isPrimaryEmailAvailable?: boolean;
  employmentType?: EmploymentType;
  orientationMode?: OrientationMode;
  transitionNotes?: string;
  installMobileApps?: YesNoChoice;
  mobileDevices?: MobileDeviceAsset[];
  title: string;
  department: string;
  location: string;
  startDate?: string;
  previousStartDate?: string | null;
  startDateHistory?: StartDateHistoryEntry[];
  hrData?: HrNewHireInput;
  itData?: ItPart2Input;
  dqEmailHtml?: string;
  executionLog?: string[];
  calendarEventId?: string | null;
  calendarICalUId?: string | null;
  calendarWebLink?: string | null;
  calendarSubject?: string | null;
  calendarStart?: string | null;
  calendarEnd?: string | null;
  calendarLocation?: string | null;
  calendarRequired?: string[];
  calendarOptional?: string[];
  calendarStatus?: CalendarInviteStatus;
  calendarError?: string | null;
  calendarRescheduleStatus?: CalendarRescheduleStatus | null;
  calendarRescheduleError?: string | null;
  offboardAction?: 'ConvertToShared' | 'DeleteMailbox';
  offboardBackupAction?: 'Retain' | 'Remove';
  offboardAutoReplyHtml?: string;
  offboardDelegates?: string[];
  offboardForwardTo?: string;
  leaveAction?: 'Activate' | 'Restore' | string;
  changeTypes?: string[];
  changesApplied?: Array<{ field: string; before: string; after: string }>;
  verificationResults?: string[];
}

export interface AliasCollisionResult {
  primaryAlias: string;
  primaryEmail: string;
  isPrimaryAvailable?: boolean;
  fallbackAlias: string;
  fallbackEmail: string;
  effectiveAlias: string;
  effectiveEmail: string;
  ruleUsed?: string;
  explanation?: string;
  statusMessage?: string;
  collisionDetected: boolean;
  collisionReason?: string;
  collisionSource?: string;
  available: boolean;
  source: 'live' | 'directory-fallback';
}

export interface OnboardDriveOption {
  id: string;
  letter: string;
  label: string;
  adGroup: string;
  sensitivity: 'standard' | 'corporate' | 'sensitive' | 'restricted';
  approvalRequired: boolean;
  approvalNote: string;
}

export const ONBOARD_DRIVE_ACCESS_OPTIONS: readonly OnboardDriveOption[] = [
  { id: 'drive-a', letter: 'A:', label: 'FLLAirport', adGroup: '07 WORK AUTHORIZATIONS Users', sensitivity: 'standard', approvalRequired: false, approvalNote: '' },
  { id: 'drive-r', letter: 'R:', label: 'Corporate Documents', adGroup: 'KEITH Corporate Documents', sensitivity: 'corporate', approvalRequired: false, approvalNote: '' },
  { id: 'drive-u', letter: 'U:', label: 'Home Folder', adGroup: 'Home Folder Users', sensitivity: 'standard', approvalRequired: false, approvalNote: '' },
  { id: 'drive-i', letter: 'I:', label: 'Accounting Data', adGroup: 'Accounting Users', sensitivity: 'sensitive', approvalRequired: true, approvalNote: 'Accounting / Finance approval required before granting.' },
  { id: 'drive-j', letter: 'J:', label: 'Accounts Payable', adGroup: 'Accounts Payable', sensitivity: 'sensitive', approvalRequired: true, approvalNote: 'Accounting / AP approval required before granting.' },
  { id: 'drive-v', letter: 'V:', label: 'Executive Team', adGroup: 'Executive Team (Private Data Users)', sensitivity: 'restricted', approvalRequired: true, approvalNote: 'STRICT: Access must be approved by Alex L or Dodie only.' },
  { id: 'drive-x', letter: 'X:', label: 'Human Resources', adGroup: 'KEITH Employee Files Users', sensitivity: 'restricted', approvalRequired: true, approvalNote: 'STRICT: HR leadership approval required (Employee Files).' },
  { id: 'drive-y', letter: 'Y:', label: 'Finance', adGroup: 'Finance Users', sensitivity: 'sensitive', approvalRequired: true, approvalNote: 'Finance leadership approval required before granting.' },
];
