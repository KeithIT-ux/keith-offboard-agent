/**
 * KeithOnboardPanel.tsx
 * ---------------------------------------------------------------------------
 * KEITH New Hire Onboarding — Micro-Phase M5.0
 *
 * Full-featured New Hire Onboarding workflow paired with Keith-DC01 (:8765):
 *   - GET /api/onboard-options (?refresh=1)
 *   - GET /api/validate-alias?alias=<alias>
 *   - POST /api/onboard (Invoke-KeithOnboard.ps1, ActivateMFA, CancelScheduled)
 * ---------------------------------------------------------------------------
 */

import { useEffect, useId, useMemo, useRef, useState, type ReactNode } from 'react';
import {
  Award,
  Braces,
  Building2,
  CalendarClock,
  Check,
  ChevronDown,
  CircleCheck,
  CircleX,
  ClipboardCopy,
  Copy,
  Eraser,
  FileText,
  History,
  KeyRound,
  LoaderCircle,
  Mail,
  Phone,
  PhoneCall,
  Play,
  RotateCcw,
  Search,
  Send,
  ServerCog,
  ShieldAlert,
  ShieldCheck,
  Smartphone,
  Sparkles,
  Terminal,
  TriangleAlert,
  UserCheck,
  UserPlus,
  Users,
  WandSparkles,
  X,
  Zap,
} from 'lucide-react';
import type { EntraUser, OffboardRunMode } from './KeithOffboardModal';
import {
  filterNoMfaStagingUsers,
  formatUsPhone10,
  isProtectedKeithOfficePhone,
  normalizeUsPhone10,
} from '../utils/keithPortalBuilders';

/* ========================================================================== */
/*  Types                                                                     */
/* ========================================================================== */

export type OnboardLicenseBundle = 'StandardAndPhone' | 'BusinessStandard' | 'BusinessBasic';

export interface OnboardLicensePool {
  skuPartNumber?: string;
  displayName?: string;
  total?: number;
  assigned?: number;
  available: number;
}

export interface OnboardPhoneRecord {
  telephoneNumber: string;
  formatted: string;
  city: string;
  state?: string;
  assignedTo?: string;
  assignedEmail?: string;
}

export interface OnboardGroupOption {
  id: string;
  displayName: string;
  mail: string;
  groupType?: string;
}

export interface NoMfaStagingUser {
  id?: string;
  displayName: string;
  email: string;
  alias?: string;
  title?: string;
  department?: string;
  accountEnabled?: boolean;
  enabled?: boolean;
}

export interface OnboardOptionsResponse {
  /** True only when populated from a live GET /api/onboard-options response (never mock defaults). */
  isLive?: boolean;
  /** ISO timestamp of when onboard-options.json was last refreshed on KEITH-DC01. */
  refreshedAt?: string | null;
  licenses: {
    businessStandard: OnboardLicensePool;
    teamsPhone: OnboardLicensePool;
    businessBasic: OnboardLicensePool;
    bundles: {
      StandardAndPhone: { available: number; outOfStock?: boolean };
      BusinessStandard: { available: number; outOfStock?: boolean };
      BusinessBasic: { available: number; outOfStock?: boolean };
    };
  };
  phones: {
    unassigned: OnboardPhoneRecord[];
    unassignedCount?: number;
    assigned: OnboardPhoneRecord[];
    locations: string[];
  };
  m365Groups: OnboardGroupOption[];
  distributionLists: OnboardGroupOption[];
  sharedMailboxes: OnboardGroupOption[];
  noMfaStagingUsers: NoMfaStagingUser[];
  offices: string[];
  departments: string[];
}

export interface AliasValidationResponse {
  alias: string;
  email: string;
  existsInAD: boolean;
  existsInM365: boolean;
  available: boolean;
}

export interface OnboardPayload {
  operation: 'OnboardUser';
  firstName: string;
  middleName: string;
  lastName: string;
  displayName: string;
  alias: string;
  email: string;
  tempPassword: string;
  licenseBundle: OnboardLicenseBundle;
  forceDqLicensePurchase: boolean;
  licenseOutOfStock: boolean;
  title: string;
  certificationAcronyms: string;
  office: string;
  startDate: string;
  department: string;
  supervisorAlias: string;
  supervisorName: string;
  supervisorEmail: string;
  excludeFromKnowBe4: boolean;
  targetOu: string;
  teamsPhoneNumber: string;
  cellPhone: string;
  m365Groups: string[];
  distributionLists: string[];
  sharedMailboxes: string[];
  addToNoMfaGroup: boolean;
  noMfaGroupId: string;
  executionMode: 'Immediate' | 'Scheduled';
  scheduledTime: string;
  submittedBy: string;
}

export interface OnboardJob {
  id: string;
  createdAt: string;
  completedAt?: string;
  status:
    | 'Scheduled (Local Dry-Run)'
    | 'Scheduled on Keith-DC01'
    | 'Sending to Keith-DC01'
    | 'Cancelling on Keith-DC01'
    | 'Cancelled on Keith-DC01'
    | 'Completed'
    | 'Failed';
  runMode: OffboardRunMode;
  payload: OnboardPayload;
  resultSummary?: string;
}

/* ========================================================================== */
/*  Constants & Fallbacks                                                     */
/* ========================================================================== */

export const KEITH_NO_MFA_GROUP_ID = '84a89bcb-0a34-43f8-abba-1bedd3429b7a';
export const KEITH_ONBOARD_PROXY_URL = '/api/onboard';
export const KEITH_ONBOARD_DIRECT_URL = 'https://keith-dc01:8765/api/onboard';
export const KEITH_ONBOARD_OPTIONS_PROXY_URL = '/api/onboard-options';
export const KEITH_ONBOARD_OPTIONS_DIRECT_URL = 'https://keith-dc01:8765/api/onboard-options';
export const KEITH_VALIDATE_ALIAS_PROXY_URL = '/api/validate-alias';
export const KEITH_VALIDATE_ALIAS_DIRECT_URL = 'https://keith-dc01:8765/api/validate-alias';
const ONBOARD_JOBS_STORAGE_KEY = 'keith_onboard_jobs';

function buildPortalApiCandidates(relativeUrl: string, directHttpsUrl: string): string[] {
  if (typeof window !== 'undefined') {
    const host = window.location.hostname.toLowerCase();
    // When served directly from Keith-DC01 over HTTPS, stay strictly same-origin
    if (host === 'keith-dc01' || host === 'keith-dc01.kaai.local' || window.location.protocol === 'https:') {
      return [relativeUrl];
    }
  }
  return [relativeUrl, directHttpsUrl];
}

export const DEFAULT_KEITH_OFFICES: readonly string[] = [
  'Pompano Beach',
  'Remote',
  'Miami',
  'Port Saint Lucie',
  'West Palm Beach',
  'Orlando',
];

export const DEFAULT_KEITH_DEPARTMENTS: readonly string[] = [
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
  'SUE',
  'Survey',
  'Transportation',
  'Utility Coordination',
];

export const OFFICE_TO_M365_GROUP: Record<string, string> = {
  'Pompano Beach': 'Corporate Office',
  Remote: 'Corporate Office Remote',
  Miami: 'Miami Office',
  'West Palm Beach': 'West Palm Office',
  'Port Saint Lucie': 'Port Saint Lucie',
  Orlando: 'Orlando Office',
};

export const KEITH_SAMPLE_ONBOARD_TICKET =
  'New Hire Onboarding Request: Please onboard Marcus A. Vance starting 2026-11-16 in the Pompano Beach office. Title: Senior Project Engineer (Certifications: PE, PSM). Department: Civil. Supervisor: Kerry Singh. Assign Standard & Phone System (AD + M365) with a Pompano Beach Teams Phone number, cell phone 954-555-0192, and add to All Site Staff, Corporate Office, and Civil groups.';

/** Empty unloaded state (zero fake seat or phone counts; isLive=false until /api/onboard-options succeeds). */
export const EMPTY_ONBOARD_OPTIONS: OnboardOptionsResponse = {
  isLive: false,
  refreshedAt: null,
  licenses: {
    businessStandard: {
      skuPartNumber: 'O365_BUSINESS_PREMIUM',
      displayName: 'Microsoft 365 Business Standard',
      total: 0,
      assigned: 0,
      available: 0,
    },
    teamsPhone: {
      skuPartNumber: 'MCOEV',
      displayName: 'Microsoft Teams Phone Standard',
      total: 0,
      assigned: 0,
      available: 0,
    },
    businessBasic: {
      skuPartNumber: 'O365_BUSINESS_ESSENTIALS',
      displayName: 'Microsoft 365 Business Basic',
      total: 0,
      assigned: 0,
      available: 0,
    },
    bundles: {
      StandardAndPhone: { available: 0, outOfStock: true },
      BusinessStandard: { available: 0, outOfStock: true },
      BusinessBasic: { available: 0, outOfStock: true },
    },
  },
  phones: {
    unassigned: [],
    unassignedCount: 0,
    assigned: [],
    locations: [],
  },
  m365Groups: [],
  distributionLists: [],
  sharedMailboxes: [],
  noMfaStagingUsers: [],
  offices: [...DEFAULT_KEITH_OFFICES],
  departments: [...DEFAULT_KEITH_DEPARTMENTS],
};

export const FALLBACK_ONBOARD_OPTIONS: OnboardOptionsResponse = {
  licenses: {
    businessStandard: {
      skuPartNumber: 'O365_BUSINESS_PREMIUM',
      displayName: 'Microsoft 365 Business Standard',
      total: 220,
      assigned: 215,
      available: 5,
    },
    teamsPhone: {
      skuPartNumber: 'MCOTEAMS_ESSENTIALS',
      displayName: 'Microsoft Teams Phone Standard',
      total: 185,
      assigned: 181,
      available: 4,
    },
    businessBasic: {
      skuPartNumber: 'O365_BUSINESS_ESSENTIALS',
      displayName: 'Microsoft 365 Business Basic',
      total: 40,
      assigned: 37,
      available: 3,
    },
    bundles: {
      StandardAndPhone: { available: 4, outOfStock: false },
      BusinessStandard: { available: 5, outOfStock: false },
      BusinessBasic: { available: 3, outOfStock: false },
    },
  },
  phones: {
    unassigned: [
      { telephoneNumber: '+19547511874', formatted: '(954) 751-1874', city: 'Pompano Beach', state: 'FL' },
      { telephoneNumber: '+19547883412', formatted: '(954) 788-3412', city: 'Pompano Beach', state: 'FL' },
      { telephoneNumber: '+13056774120', formatted: '(305) 677-4120', city: 'Miami', state: 'FL' },
      { telephoneNumber: '+15618293105', formatted: '(561) 829-3105', city: 'West Palm Beach', state: 'FL' },
      { telephoneNumber: '+14079012284', formatted: '(407) 901-2284', city: 'Orlando', state: 'FL' },
      { telephoneNumber: '+17722048810', formatted: '(772) 204-8810', city: 'Port Saint Lucie', state: 'FL' },
    ],
    assigned: [
      {
        telephoneNumber: '+19547883400',
        formatted: '(954) 788-3400',
        city: 'Pompano Beach',
        assignedTo: 'KEITH Main Line',
        assignedEmail: 'IT@keithteam.com',
      },
    ],
    locations: ['Pompano Beach', 'Miami', 'West Palm Beach', 'Orlando', 'Port Saint Lucie'],
  },
  m365Groups: [
    { id: 'mg-all-site-staff', displayName: 'All Site Staff', mail: 'allsitestaff@keithteam.com' },
    { id: 'mg-corp-office', displayName: 'Corporate Office', mail: 'corporateoffice@keithteam.com' },
    { id: 'mg-corp-remote', displayName: 'Corporate Office Remote', mail: 'corporateremote@keithteam.com' },
    { id: 'mg-miami-office', displayName: 'Miami Office', mail: 'miamioffice@keithteam.com' },
    { id: 'mg-wpb-office', displayName: 'West Palm Office', mail: 'westpalmoffice@keithteam.com' },
    { id: 'mg-psl-office', displayName: 'Port Saint Lucie', mail: 'portsaintlucie@keithteam.com' },
    { id: 'mg-orlando-office', displayName: 'Orlando Office', mail: 'orlandooffice@keithteam.com' },
    { id: 'mg-cei', displayName: 'CEI', mail: 'cei@keithteam.com' },
    { id: 'mg-civil', displayName: 'Civil', mail: 'civil@keithteam.com' },
    { id: 'mg-corporate', displayName: 'Corporate', mail: 'corporate@keithteam.com' },
    { id: 'mg-finance', displayName: 'Finance', mail: 'finance@keithteam.com' },
    { id: 'mg-hr', displayName: 'HR', mail: 'hr@keithteam.com' },
    { id: 'mg-it', displayName: 'IT', mail: 'itgroup@keithteam.com' },
    { id: 'mg-landscape', displayName: 'Landscape Architecture', mail: 'landscape@keithteam.com' },
    { id: 'mg-mkt-fdot', displayName: 'Marketing FDOT', mail: 'marketingfdot@keithteam.com' },
    { id: 'mg-mkt-p2', displayName: 'Marketing P2', mail: 'marketingp2@keithteam.com' },
    { id: 'mg-operations', displayName: 'Operations', mail: 'operations@keithteam.com' },
    { id: 'mg-planning', displayName: 'Planning', mail: 'planning@keithteam.com' },
    { id: 'mg-sue', displayName: 'SUE', mail: 'sue@keithteam.com' },
    { id: 'mg-survey', displayName: 'Survey', mail: 'survey@keithteam.com' },
    { id: 'mg-transportation', displayName: 'Transportation', mail: 'transportation@keithteam.com' },
    { id: 'mg-utility-coord', displayName: 'Utility Coordination', mail: 'utilitycoordination@keithteam.com' },
  ],
  distributionLists: [
    { id: 'dl-cei', displayName: 'CEI Distribution', mail: 'dl-cei@keithteam.com' },
    { id: 'dl-civil', displayName: 'Civil Engineers', mail: 'dl-civil@keithteam.com' },
    { id: 'dl-survey', displayName: 'Survey Team', mail: 'dl-survey@keithteam.com' },
    { id: 'dl-pm', displayName: 'Project Managers', mail: 'dl-pm@keithteam.com' },
  ],
  sharedMailboxes: [
    { id: 'sm-it', displayName: 'IT Support', mail: 'IT@keithteam.com' },
    { id: 'sm-hr', displayName: 'HR Shared', mail: 'HR@keithteam.com' },
    { id: 'sm-proposals', displayName: 'Proposals Mailbox', mail: 'proposals@keithteam.com' },
  ],
  noMfaStagingUsers: [],
  offices: [...DEFAULT_KEITH_OFFICES],
  departments: [...DEFAULT_KEITH_DEPARTMENTS],
};

/* ========================================================================== */
/*  Helpers                                                                   */
/* ========================================================================== */

const stripNonAlphaNum = (s: string) => s.replace(/[^a-zA-Z0-9]/g, '');
const stripNameChars = (s: string) => s.replace(/[^a-zA-Z0-9]/g, '');

export function buildDisplayName(first: string, middle: string, last: string): string {
  return [first.trim(), middle.trim(), last.trim()].filter(Boolean).join(' ');
}

export function buildDefaultAlias(first: string, last: string): string {
  const f = stripNonAlphaNum(first).toLowerCase();
  const l = stripNonAlphaNum(last).toLowerCase();
  if (!f && !l) return '';
  if (!l) return f;
  return `${f.slice(0, 1)}${l}`;
}

const PASSWORD_WORDS_A = ['Wrong', 'Bright', 'Swift', 'Noble', 'Clear', 'Grand', 'Prime', 'Fresh', 'Brave', 'Calm'];
const PASSWORD_WORDS_B = ['Mayor', 'River', 'Stone', 'Harbor', 'Falcon', 'Summit', 'Bridge', 'Anchor', 'Cedar', 'Beacon'];
const PASSWORD_SYMBOLS = ['*', '!', '#', '$', '@'];

/** Generates an 8–16 character password in the KEITH `2Wrong*Mayor2` format. */
export function generateKeithTempPassword(): string {
  const d = Math.floor(Math.random() * 8) + 2;
  const w1 = PASSWORD_WORDS_A[Math.floor(Math.random() * PASSWORD_WORDS_A.length)];
  const w2 = PASSWORD_WORDS_B[Math.floor(Math.random() * PASSWORD_WORDS_B.length)];
  const sym = PASSWORD_SYMBOLS[Math.floor(Math.random() * PASSWORD_SYMBOLS.length)];
  return `${d}${w1}${sym}${w2}${d}`;
}

/** Validates 8-16 chars, no whitespace, and matching leading/trailing digit. */
export function isValidKeithTempPassword(pwd: string): boolean {
  return pwd.length >= 8 && pwd.length <= 16 && /^(\d)\S*\1$/.test(pwd);
}

/** Auto-formats a 10-digit US cell number as `954.xxx.xxxx`. */
export function formatCellPhoneDot(input: string): string {
  const digits = input.replace(/\D/g, '');
  const ten = digits.length === 11 && digits.startsWith('1') ? digits.slice(1) : digits;
  if (ten.length === 10) {
    return `${ten.slice(0, 3)}.${ten.slice(3, 6)}.${ten.slice(6, 10)}`;
  }
  return input;
}

/** Normalizes any phone string to E.164 `+1XXXXXXXXXX` for comparison. */
export function normalizeE164Phone(input: string): string {
  const digits = input.replace(/\D/g, '');
  if (!digits) return '';
  if (digits.length === 10) return `+1${digits}`;
  if (digits.length === 11 && digits.startsWith('1')) return `+${digits}`;
  return input.trim().startsWith('+') ? `+${digits}` : input.trim();
}

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

function loadOnboardJobs(): OnboardJob[] {
  try {
    const raw = localStorage.getItem(ONBOARD_JOBS_STORAGE_KEY);
    if (!raw) return [];
    const parsed = JSON.parse(raw) as unknown;
    return Array.isArray(parsed) ? (parsed as OnboardJob[]) : [];
  } catch {
    return [];
  }
}

function saveOnboardJobs(jobs: OnboardJob[]) {
  try {
    localStorage.setItem(ONBOARD_JOBS_STORAGE_KEY, JSON.stringify(jobs.slice(0, 40)));
  } catch {
    /* ignore quota errors */
  }
}

/** Matches department name to M365 Group or DL displayNames. */
export function matchesDepartmentGroup(groupName: string, department: string): boolean {
  const g = groupName.trim().toLowerCase();
  const d = department.trim().toLowerCase();
  if (!g || !d) return false;
  if (g === d) return true;
  if (d === 'landscape' && (g === 'landscape architecture' || g.startsWith('landscape'))) return true;
  if (g === `${d} department` || g === `${d} team` || g === `${d} group`) return true;
  return false;
}

/** Computes auto-prechecked M365 Groups & DLs for a given Office + Department. */
export function computeAutoGroups(
  office: string,
  department: string,
  m365Groups: OnboardGroupOption[],
  distributionLists: OnboardGroupOption[],
): { m365: string[]; dls: string[] } {
  const m365Set = new Set<string>();
  const dlSet = new Set<string>();

  // 1) Always precheck "All Site Staff"
  const allSite = m365Groups.find((g) => g.displayName.toLowerCase() === 'all site staff');
  m365Set.add(allSite ? allSite.displayName : 'All Site Staff');

  // 2) By Office
  const officeGroupTarget = OFFICE_TO_M365_GROUP[office];
  if (officeGroupTarget) {
    const found = m365Groups.find((g) => g.displayName.toLowerCase() === officeGroupTarget.toLowerCase());
    m365Set.add(found ? found.displayName : officeGroupTarget);
  }

  // 3) By Department
  if (department) {
    for (const g of m365Groups) {
      if (matchesDepartmentGroup(g.displayName, department)) m365Set.add(g.displayName);
    }
    for (const dl of distributionLists) {
      if (matchesDepartmentGroup(dl.displayName, department)) dlSet.add(dl.displayName);
    }
  }

  return { m365: [...m365Set], dls: [...dlSet] };
}

/** Normalizes raw live `/api/onboard-options` JSON from Keith-DC01 without injecting mock license or phone counts. */
export function normalizeOnboardOptions(raw: unknown): OnboardOptionsResponse {
  if (!raw || typeof raw !== 'object') {
    throw new Error('Invalid /api/onboard-options payload.');
  }
  const r = raw as Record<string, unknown>;

  const toFiniteInt = (val: unknown): number | null => {
    if (typeof val === 'number' && Number.isFinite(val)) return Math.trunc(val);
    if (typeof val === 'string' && val.trim() !== '' && Number.isFinite(Number(val))) {
      return Math.trunc(Number(val));
    }
    return null;
  };

  const extractPool = (
    p: unknown,
    defaultSku: string,
    defaultDisplayName: string,
  ): OnboardLicensePool => {
    if (!p || typeof p !== 'object') {
      return {
        skuPartNumber: defaultSku,
        displayName: defaultDisplayName,
        total: 0,
        assigned: 0,
        available: 0,
      };
    }
    const o = p as Record<string, unknown>;
    const prepaid =
      o.prepaidUnits && typeof o.prepaidUnits === 'object'
        ? (o.prepaidUnits as Record<string, unknown>)
        : null;
    const total =
      toFiniteInt(o.total) ??
      toFiniteInt(o.enabled) ??
      toFiniteInt(prepaid?.enabled) ??
      0;
    const assigned =
      toFiniteInt(o.assigned) ??
      toFiniteInt(o.consumed) ??
      toFiniteInt(o.consumedUnits) ??
      0;
    const explicitAvail = toFiniteInt(o.available);
    const available = Math.max(0, explicitAvail ?? total - assigned);
    return {
      skuPartNumber:
        typeof o.skuPartNumber === 'string'
          ? o.skuPartNumber
          : typeof o.SkuPartNumber === 'string'
            ? o.SkuPartNumber
            : defaultSku,
      displayName:
        typeof o.displayName === 'string'
          ? o.displayName
          : typeof o.DisplayName === 'string'
            ? o.DisplayName
            : defaultDisplayName,
      total: total || available + assigned,
      assigned,
      available,
    };
  };

  let bsRaw: unknown = null;
  let tpRaw: unknown = null;
  let bbRaw: unknown = null;
  let bundlesRaw: Record<string, unknown> = {};

  if (Array.isArray(r.licenses)) {
    for (const entry of r.licenses) {
      if (!entry || typeof entry !== 'object') continue;
      const e = entry as Record<string, unknown>;
      const sku = String(e.skuPartNumber ?? e.SkuPartNumber ?? '').trim().toUpperCase();
      if (sku === 'O365_BUSINESS_PREMIUM' || sku === 'SMB_BUSINESS_PREMIUM') bsRaw = e;
      else if (sku === 'MCOEV' || sku === 'TEAMS_PHONE_STANDARD' || sku === 'MCOTEAMS_ESSENTIALS') tpRaw = e;
      else if (sku === 'O365_BUSINESS_ESSENTIALS' || sku === 'SMB_BUSINESS_ESSENTIALS') bbRaw = e;
    }
  } else if (r.licenses && typeof r.licenses === 'object') {
    const lic = r.licenses as Record<string, unknown>;
    bsRaw = lic.businessStandard ?? lic.O365_BUSINESS_PREMIUM ?? lic.SMB_BUSINESS_PREMIUM;
    tpRaw = lic.teamsPhone ?? lic.MCOEV ?? lic.TEAMS_PHONE_STANDARD ?? lic.MCOTEAMS_ESSENTIALS;
    bbRaw = lic.businessBasic ?? lic.O365_BUSINESS_ESSENTIALS ?? lic.SMB_BUSINESS_ESSENTIALS;
    bundlesRaw = lic.bundles && typeof lic.bundles === 'object' ? (lic.bundles as Record<string, unknown>) : {};
  }

  const bs = extractPool(bsRaw, 'O365_BUSINESS_PREMIUM', 'Microsoft 365 Business Standard');
  const tp = extractPool(tpRaw, 'MCOEV', 'Microsoft Teams Phone Standard');
  const bb = extractPool(bbRaw, 'O365_BUSINESS_ESSENTIALS', 'Microsoft 365 Business Basic');
  const bundleAvail = (key: string, computedAvail: number) => {
    const b = bundlesRaw[key];
    if (b && typeof b === 'object') {
      const av = toFiniteInt((b as { available?: unknown }).available);
      if (av !== null) return { available: Math.max(0, av), outOfStock: av <= 0 };
    }
    return { available: Math.max(0, computedAvail), outOfStock: computedAvail <= 0 };
  };

  const phonesRaw = (r.phones && typeof r.phones === 'object' ? r.phones : {}) as Record<string, unknown>;
  const normPhones = (arr: unknown): OnboardPhoneRecord[] => {
    if (!Array.isArray(arr)) return [];
    return arr
      .filter((x): x is Record<string, unknown> => !!x && typeof x === 'object')
      .map((x) => {
        const tel = String(x.telephoneNumber ?? x.TelephoneNumber ?? x.number ?? x.phone ?? '').trim();
        return {
          telephoneNumber: tel,
          formatted: String(x.formatted ?? x.display ?? tel).trim(),
          city: String(x.city ?? x.City ?? x.location ?? 'Florida').trim(),
          state: typeof x.state === 'string' ? x.state : 'FL',
          assignedTo: typeof x.assignedTo === 'string' ? x.assignedTo : typeof x.displayName === 'string' ? x.displayName : undefined,
          assignedEmail: typeof x.assignedEmail === 'string' ? x.assignedEmail : typeof x.userPrincipalName === 'string' ? x.userPrincipalName : undefined,
        };
      })
      .filter((x) => x.telephoneNumber.length > 0);
  };

  const normGroups = (arr: unknown, fb: OnboardGroupOption[]): OnboardGroupOption[] => {
    if (!Array.isArray(arr)) return fb;
    return arr
      .map((x, idx): OnboardGroupOption | null => {
        if (typeof x === 'string') {
          return { id: `g-${idx}-${x}`, displayName: x, mail: '' };
        }
        if (!x || typeof x !== 'object') return null;
        const o = x as Record<string, unknown>;
        const displayName = String(o.displayName ?? o.name ?? o.alias ?? '').trim();
        if (!displayName) return null;
        return {
          id: String(o.id ?? o.mail ?? displayName),
          displayName,
          mail: String(o.mail ?? o.email ?? o.primarySmtpAddress ?? '').trim(),
          groupType: typeof o.groupType === 'string' ? o.groupType : undefined,
        };
      })
      .filter((x): x is OnboardGroupOption => x !== null);
  };

  const normStaging = (arr: unknown): NoMfaStagingUser[] => {
    if (!Array.isArray(arr)) return [];
    return arr
      .filter((x): x is Record<string, unknown> => !!x && typeof x === 'object')
      .map((x) => ({
        id: typeof x.id === 'string' ? x.id : undefined,
        displayName: String(x.displayName ?? x.name ?? x.email ?? '').trim(),
        email: String(x.email ?? x.mail ?? x.userPrincipalName ?? '').trim(),
        alias: typeof x.alias === 'string' ? x.alias : undefined,
        title: typeof x.title === 'string' ? x.title : typeof x.jobTitle === 'string' ? x.jobTitle : undefined,
        department: typeof x.department === 'string' ? x.department : undefined,
        accountEnabled: typeof x.accountEnabled === 'boolean' ? x.accountEnabled : undefined,
        enabled: typeof x.enabled === 'boolean' ? x.enabled : undefined,
      }))
      .filter((u) => u.email.length > 0);
  };

  const assigned = normPhones(phonesRaw.assigned);
  const assignedDigitsSet = new Set(assigned.map((p) => normalizeUsPhone10(p.telephoneNumber)).filter(Boolean));
  const rawUnassignedList = Array.isArray(phonesRaw.unassigned) ? phonesRaw.unassigned : [];
  const dedupUnassignedMap = new Map<string, OnboardPhoneRecord>();
  for (const item of rawUnassignedList) {
    if (!item || typeof item !== 'object') continue;
    const x = item as Record<string, unknown>;
    const rawTel = String(x.telephoneNumber ?? x.TelephoneNumber ?? x.number ?? x.phone ?? '').trim();
    const d10 = normalizeUsPhone10(rawTel);
    if (!d10 || isProtectedKeithOfficePhone(d10) || assignedDigitsSet.has(d10)) continue;

    const status = String(x.pstnAssignmentStatus ?? x.PstnAssignmentStatus ?? '').trim();
    if (status && status.toLowerCase() !== 'unassigned') continue;
    if (x.assignedTo || x.assignedEmail || x.assignedPstnTargetId || x.AssignedPstnTargetId) continue;

    const capsRaw = x.capabilities ?? x.Capabilities;
    if (Array.isArray(capsRaw) && capsRaw.length > 0) {
      const capsStr = capsRaw.map((c) => String(c)).join(',');
      if (!/\bUserAssignment\b/i.test(capsStr)) continue;
    }

    const e164 = `+1${d10}`;
    const city = String(x.city ?? x.City ?? x.location ?? 'Florida').trim() || 'Florida';
    const state = typeof x.state === 'string' && x.state.trim() ? x.state.trim() : 'FL';
    const existing = dedupUnassignedMap.get(d10);
    if (!existing || (existing.city.toLowerCase() === 'florida' && city.toLowerCase() !== 'florida')) {
      dedupUnassignedMap.set(d10, {
        telephoneNumber: e164,
        formatted: formatUsPhone10(d10),
        city,
        state,
      });
    }
  }
  const unassigned = [...dedupUnassignedMap.values()].sort((a, b) =>
    a.telephoneNumber.localeCompare(b.telephoneNumber),
  );
  const locations = Array.isArray(phonesRaw.locations)
    ? phonesRaw.locations.map((l) => String(l)).filter(Boolean)
    : [...new Set(unassigned.map((p) => p.city))];

  const refreshedAtRaw = r.refreshedAt ?? r.generatedAt ?? r.updatedAt ?? r.timestamp;
  const refreshedAt =
    typeof refreshedAtRaw === 'string' && refreshedAtRaw.trim()
      ? refreshedAtRaw.trim()
      : new Date().toISOString();

  return {
    isLive: true,
    refreshedAt,
    licenses: {
      businessStandard: bs,
      teamsPhone: tp,
      businessBasic: bb,
      bundles: {
        StandardAndPhone: bundleAvail('StandardAndPhone', Math.min(bs.available, tp.available)),
        BusinessStandard: bundleAvail('BusinessStandard', bs.available),
        BusinessBasic: bundleAvail('BusinessBasic', bb.available),
      },
    },
    phones: {
      unassigned,
      unassignedCount: unassigned.length,
      assigned,
      locations,
    },
    m365Groups: normGroups(r.m365Groups, []),
    distributionLists: normGroups(r.distributionLists, []),
    sharedMailboxes: normGroups(r.sharedMailboxes, []),
    noMfaStagingUsers: filterNoMfaStagingUsers(normStaging(r.noMfaStagingUsers)),
    offices:
      Array.isArray(r.offices) && r.offices.length > 0
        ? r.offices.map((o) => String(o))
        : [...DEFAULT_KEITH_OFFICES],
    departments:
      Array.isArray(r.departments) && r.departments.length > 0
        ? r.departments.map((d) => String(d))
        : [...DEFAULT_KEITH_DEPARTMENTS],
  };
}

export async function fetchKeithOnboardOptions(refresh = false): Promise<OnboardOptionsResponse> {
  const suffix = refresh ? '?refresh=1' : '';
  const urls = buildPortalApiCandidates(
    `${KEITH_ONBOARD_OPTIONS_PROXY_URL}${suffix}`,
    `${KEITH_ONBOARD_OPTIONS_DIRECT_URL}${suffix}`,
  );
  const timeoutMs = refresh ? 60_000 : 30_000;
  let lastErr = 'Unreachable';

  for (const url of urls) {
    try {
      const res = await fetch(url, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        cache: 'no-store',
        signal: AbortSignal.timeout(timeoutMs),
      });
      if (!res.ok) {
        lastErr = `HTTP ${res.status}`;
        continue;
      }
      const text = await res.text();
      if (/^\s*<!doctype html/i.test(text)) {
        lastErr = 'HTML response';
        continue;
      }
      return normalizeOnboardOptions(JSON.parse(text));
    } catch (err) {
      lastErr = err instanceof Error ? err.message : String(err);
    }
  }
  throw new Error(lastErr);
}

export interface LiveNoMfaMembersResponse {
  ok: boolean;
  refreshedAt?: string;
  count: number;
  noMfaStagingUsers: NoMfaStagingUser[];
  error?: string;
}

export interface ActivateNoMfaResponse {
  ok: boolean;
  dryRun?: boolean;
  verifiedRemoved?: boolean;
  removedUser?: { id?: string; displayName: string; email: string };
  user?: { id?: string; displayName: string; email: string };
  refreshedAt?: string;
  noMfaStagingUsers?: NoMfaStagingUser[];
  error?: string;
}

export async function fetchLiveNoMfaMembers(
  callerEmail: string,
  callerRole: string,
): Promise<LiveNoMfaMembersResponse> {
  const res = await fetch('/api/no-mfa/members', {
    method: 'GET',
    headers: {
      Accept: 'application/json',
      'x-keith-user-email': callerEmail,
      'x-keith-user-role': callerRole,
    },
    cache: 'no-store',
    signal: AbortSignal.timeout(35_000),
  });
  const text = await res.text();
  let parsed: Partial<LiveNoMfaMembersResponse> = {};
  try {
    parsed = JSON.parse(text) as Partial<LiveNoMfaMembersResponse>;
  } catch {
    /* raw error text */
  }
  if (!res.ok || !parsed.ok) {
    throw new Error(parsed.error || text || `HTTP ${res.status}`);
  }
  const normalizedUsers = filterNoMfaStagingUsers(
    Array.isArray(parsed.noMfaStagingUsers) ? parsed.noMfaStagingUsers : [],
  );
  return {
    ok: true,
    refreshedAt: parsed.refreshedAt,
    count: normalizedUsers.length,
    noMfaStagingUsers: normalizedUsers,
  };
}

export async function activateNoMfaUser(params: {
  userId?: string;
  email: string;
  userPrincipalName?: string;
  displayName?: string;
  isDryRun: boolean;
  callerEmail: string;
  callerRole: string;
}): Promise<ActivateNoMfaResponse> {
  let res: Response;
  try {
    res = await fetch('/api/no-mfa/activate', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
        'x-keith-user-email': params.callerEmail,
        'x-keith-user-role': params.callerRole,
      },
      body: JSON.stringify({
        userId: params.userId,
        email: params.email,
        userPrincipalName: params.userPrincipalName || params.email,
        displayName: params.displayName,
        isDryRun: params.isDryRun,
      }),
      signal: AbortSignal.timeout(45_000),
    });
  } catch (err) {
    const isTimeout =
      err instanceof DOMException
        ? err.name === 'TimeoutError' || err.name === 'AbortError'
        : err instanceof Error && /timeout|abort/i.test(`${err.name} ${err.message}`);
    return {
      ok: false,
      dryRun: params.isDryRun,
      verifiedRemoved: false,
      error: isTimeout
        ? 'Request timed out waiting for Entra verification — click Refresh Staging List to confirm status.'
        : err instanceof Error
          ? err.message
          : 'Unable to reach /api/no-mfa/activate.',
    };
  }
  const text = await res.text();
  let parsed: Partial<ActivateNoMfaResponse> = {};
  try {
    parsed = JSON.parse(text) as Partial<ActivateNoMfaResponse>;
  } catch {
    /* non-JSON */
  }
  const normalizedUsers = Array.isArray(parsed.noMfaStagingUsers)
    ? filterNoMfaStagingUsers(parsed.noMfaStagingUsers)
    : undefined;
  if (!res.ok || !parsed.ok) {
    return {
      ok: false,
      dryRun: Boolean(parsed.dryRun),
      verifiedRemoved: false,
      noMfaStagingUsers: normalizedUsers,
      refreshedAt: parsed.refreshedAt,
      error: parsed.error || text || `HTTP ${res.status}`,
    };
  }
  return {
    ok: true,
    dryRun: Boolean(parsed.dryRun),
    verifiedRemoved: Boolean(parsed.verifiedRemoved),
    removedUser: parsed.removedUser,
    user: parsed.user,
    refreshedAt: parsed.refreshedAt,
    noMfaStagingUsers: normalizedUsers,
  };
}

export async function validateKeithAlias(
  alias: string,
  directory: EntraUser[],
): Promise<AliasValidationResponse & { source: 'live' | 'directory-fallback' }> {
  const clean = stripNonAlphaNum(alias).toLowerCase();
  const email = `${clean}@keithteam.com`;
  const inDir = directory.some((u) => u.alias.toLowerCase() === clean || u.mail.toLowerCase() === email);
  const urls = buildPortalApiCandidates(
    `${KEITH_VALIDATE_ALIAS_PROXY_URL}?alias=${encodeURIComponent(clean)}`,
    `${KEITH_VALIDATE_ALIAS_DIRECT_URL}?alias=${encodeURIComponent(clean)}`,
  );

  for (const url of urls) {
    try {
      const res = await fetch(url, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        cache: 'no-store',
        signal: AbortSignal.timeout(8_000),
      });
      if (!res.ok) continue;
      const text = await res.text();
      if (/^\s*<!doctype html/i.test(text)) continue;
      const parsed = JSON.parse(text) as Partial<AliasValidationResponse>;
      const existsInAD = Boolean(parsed.existsInAD) || inDir;
      const existsInM365 = Boolean(parsed.existsInM365) || inDir;
      const available = typeof parsed.available === 'boolean' ? parsed.available && !inDir : !existsInAD && !existsInM365;
      return {
        alias: clean,
        email: parsed.email || email,
        existsInAD,
        existsInM365,
        available,
        source: 'live',
      };
    } catch {
      /* try next candidate */
    }
  }

  return {
    alias: clean,
    email,
    existsInAD: inDir,
    existsInM365: inDir,
    available: !inDir,
    source: 'directory-fallback',
  };
}

export async function postKeithOnboard(body: unknown): Promise<{ ok: boolean; status: number; data: unknown; text: string }> {
  const urls = buildPortalApiCandidates(KEITH_ONBOARD_PROXY_URL, KEITH_ONBOARD_DIRECT_URL);
  let lastError = 'Could not reach Keith-DC01 /api/onboard';

  for (const url of urls) {
    try {
      const res = await fetch(url, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(25_000),
      });
      const text = await res.text();
      if ((res.status === 404 || res.status === 405 || /^\s*<!doctype html/i.test(text)) && url === KEITH_ONBOARD_PROXY_URL) {
        continue;
      }
      let data: unknown = null;
      try {
        data = text ? JSON.parse(text) : null;
      } catch {
        data = null;
      }
      return { ok: res.ok, status: res.status, data, text };
    } catch (err) {
      lastError = err instanceof Error ? err.message : String(err);
    }
  }
  throw new Error(lastError);
}

/* ========================================================================== */
/*  Live DQ Handoff HTML & Script Output Builders                             */
/* ========================================================================== */

export function buildDqOnboardEmailHtml(p: OnboardPayload): string {
  const needsDqLicense = p.licenseOutOfStock || p.forceDqLicensePurchase;
  const bundleLabel =
    p.licenseBundle === 'StandardAndPhone'
      ? 'Microsoft 365 Business Standard + Microsoft Teams Phone Standard'
      : p.licenseBundle === 'BusinessStandard'
        ? 'Microsoft 365 Business Standard'
        : 'Microsoft 365 Business Basic (Cloud-Only)';

  const ccList = [
    'IT@keithteam.com',
    'denglish@keithteam.com',
    'amorales@keithteam.com',
    'nconnors@keithteam.com',
    'rmagee@keithteam.com',
    'jwerthaiser@keithteam.com',
    p.submittedBy,
  ]
    .filter((v, i, a) => v && a.findIndex((x) => x.toLowerCase() === v.toLowerCase()) === i)
    .join(', ');

  return [
    `<div style="font-family:'Segoe UI',system-ui,sans-serif;font-size:13px;line-height:1.5;color:#1f1b24;">`,
    `<p style="margin:0 0 10px;"><strong>From:</strong> IT@keithteam.com<br/>`,
    `<strong>To:</strong> helpdesk@dynamicquest.com<br/>`,
    `<strong>CC:</strong> ${escapeHtml(ccList)}<br/>`,
    `<strong>Subject:</strong> [KEITH New Hire Onboarding] ${escapeHtml(p.displayName || '(New Hire)')} (${escapeHtml(p.email || 'alias@keithteam.com')}) — Start ${escapeHtml(p.startDate || 'TBD')}</p>`,
    `<hr style="border:none;border-top:1px solid #d1d5db;margin:10px 0;"/>`,
    `<h4 style="margin:8px 0 6px;color:#4C4256;">Section 1 — Dynamic Quest MSP Action Checklist</h4>`,
    `<ul style="margin:0 0 12px;padding-left:18px;">`,
    needsDqLicense
      ? `<li style="color:#b45309;font-weight:600;">[ACTION REQUIRED — LICENSE PURCHASE] Purchase &amp; assign <u>${escapeHtml(bundleLabel)}</u> in Microsoft 365 Admin Center for <strong>${escapeHtml(p.email)}</strong>. (Keith-DC01 5-minute background watcher is waiting to complete Calendar, Teams Phone &amp; Group setup automatically upon detection.)</li>`
      : `<li><strong>M365 Licensing:</strong> Assigned automatically by Keith-DC01 (${escapeHtml(bundleLabel)}). No license purchase needed.</li>`,
    p.excludeFromKnowBe4
      ? `<li><strong>KnowBe4 (KB4):</strong> EXCLUDED — Placed in <code>OU=KB4 Exclusions</code>. Do not enroll in KnowBe4 training.</li>`
      : `<li><strong>KnowBe4 (KB4):</strong> Enroll <strong>${escapeHtml(p.email)}</strong> in KnowBe4 security awareness training under department <strong>${escapeHtml(p.department || 'General')}</strong>.</li>`,
    `<li><strong>INKY Email Protection:</strong> Verify INKY spam/phishing banner profile is active for <strong>${escapeHtml(p.email)}</strong>.</li>`,
    `<li><strong>Kaseya 365 / Spanning Cloud Backup:</strong> Activate M365 Exchange/OneDrive backup seat for <strong>${escapeHtml(p.email)}</strong>.</li>`,
    `</ul>`,
    `<h4 style="margin:8px 0 6px;color:#327864;">Section 2 — Completed Automatically by Keith-DC01</h4>`,
    `<ul style="margin:0;padding-left:18px;">`,
    `<li><strong>Account &amp; OU:</strong> ${
      p.licenseBundle === 'BusinessBasic'
        ? 'Cloud-Only Entra ID user created via New-MgUser'
        : `On-Prem AD user created in <code>${escapeHtml(p.targetOu)}</code> + added to <code>DUO Users</code> + 2x Delta Entra Connect Sync`
    }</li>`,
    `<li><strong>Title / Dept / Office:</strong> ${escapeHtml(p.title || '—')}${p.certificationAcronyms ? ` (Certs -Fax: ${escapeHtml(p.certificationAcronyms)})` : ''} · ${escapeHtml(p.department || '—')} · ${escapeHtml(p.office || '—')}</li>`,
    `<li><strong>Supervisor:</strong> ${escapeHtml(p.supervisorName || '—')}${p.supervisorEmail ? ` (${escapeHtml(p.supervisorEmail)})` : ''}</li>`,
    `<li><strong>Teams Phone / Cell:</strong> Teams: ${escapeHtml(p.teamsPhoneNumber || 'None')} · Cell: ${escapeHtml(p.cellPhone || 'None')}</li>`,
    `<li><strong>No MFA PC Setup Staging:</strong> Added to <code>No MFA</code> (${KEITH_NO_MFA_GROUP_ID}) for initial IT PC setup</li>`,
    `<li><strong>M365 Groups (${p.m365Groups.length}):</strong> ${escapeHtml(p.m365Groups.join(', ') || 'None')}</li>`,
    `<li><strong>Distribution Lists (${p.distributionLists.length}):</strong> ${escapeHtml(p.distributionLists.join(', ') || 'None')}</li>`,
    `<li><strong>Shared Mailboxes (${p.sharedMailboxes.length}):</strong> ${escapeHtml(p.sharedMailboxes.join(', ') || 'None')}</li>`,
    `</ul>`,
    `</div>`,
  ].join('\n');
}

export function buildDqCopyPasteSummary(p: OnboardPayload): string {
  const needsDqLicense = p.licenseOutOfStock || p.forceDqLicensePurchase;
  return [
    `=== KEITH NEW HIRE ONBOARDING SUMMARY ===`,
    `Employee      : ${p.displayName || '—'} (${p.email || '—'})`,
    `Temp Password : ${p.tempPassword || '—'}`,
    `Start Date    : ${p.startDate || '—'} (${p.executionMode === 'Scheduled' ? `Scheduled ${p.scheduledTime}` : 'Immediate'})`,
    `Title / Certs : ${p.title || '—'}${p.certificationAcronyms ? ` [${p.certificationAcronyms}]` : ''}`,
    `Office / Dept : ${p.office || '—'} / ${p.department || '—'}`,
    `Supervisor    : ${p.supervisorName || '—'} (${p.supervisorAlias || '—'})`,
    `License Tier  : ${p.licenseBundle}${needsDqLicense ? ' [DQ PURCHASE REQUESTED -> 5-MIN WATCHER ARMED]' : ' [In-Stock Assigned]'}`,
    `AD Target OU  : ${p.targetOu}`,
    `Teams Phone   : ${p.teamsPhoneNumber || 'N/A'}`,
    `Cell Phone    : ${p.cellPhone || 'N/A'}`,
    `No MFA Staging: Added to No MFA (${p.noMfaGroupId}) for PC setup`,
    `M365 Groups   : ${p.m365Groups.join(', ') || 'None'}`,
    `Dist Lists    : ${p.distributionLists.join(', ') || 'None'}`,
    `Shared Boxes  : ${p.sharedMailboxes.join(', ') || 'None'}`,
    `MSP Handoff   : Automated email from IT@keithteam.com -> helpdesk@dynamicquest.com (KnowBe4, INKY, Kaseya Backup)`,
  ].join('\n');
}

/* ========================================================================== */
/*  AI Quick-Fill for New Hire Ticket                                         */
/* ========================================================================== */

export interface OnboardQuickFillResult {
  firstName: string;
  middleName: string;
  lastName: string;
  title: string;
  certificationAcronyms: string;
  startDate: string;
  office: string;
  department: string;
  licenseBundle: OnboardLicenseBundle;
  supervisorAlias: string;
  cellPhone: string;
  teamsPhoneNumber: string;
  m365Groups: string[];
  notes: string[];
}

export function extractOnboardFieldsLocally(
  text: string,
  directory: EntraUser[],
  options: OnboardOptionsResponse,
): OnboardQuickFillResult {
  const notes: string[] = [];
  let firstName = '';
  let middleName = '';
  let lastName = '';

  const nameMatch =
    text.match(/(?:onboard|hire|employee|name)\s*(?:request)?\s*(?:for|:)?\s*([A-Z][a-z]+)(?:\s+([A-Z]\.?|[A-Z][a-z]+))?\s+([A-Z][a-zA-Z-]+)\b/) ||
    text.match(/\bfor\s+([A-Z][a-z]+)(?:\s+([A-Z]\.?|[A-Z][a-z]+))?\s+([A-Z][a-zA-Z-]+)\b/);
  if (nameMatch) {
    firstName = stripNameChars(nameMatch[1] ?? '');
    middleName = stripNameChars(nameMatch[2] ?? '');
    lastName = stripNameChars(nameMatch[3] ?? '');
  }

  const titleMatch = text.match(/\bTitle\s*:\s*([^(\n.;,]+)/i);
  const title = titleMatch ? titleMatch[1].trim() : '';

  const certMatch = text.match(/\b(?:Certifications?|Certs?|Acronyms?)\s*:\s*([A-Za-z,\s]+)/i);
  const certificationAcronyms = certMatch
    ? certMatch[1]
        .split(/[,\s]+/)
        .map((c) => c.trim().toUpperCase())
        .filter((c) => /^(?:PE|EI|PSM|PLA|AICP|PMP|LEED|SIT|CST)$/.test(c))
        .join(', ')
    : '';

  const dateMatch = text.match(/\b(20\d{2}-\d{2}-\d{2})\b/);
  const startDate = dateMatch ? dateMatch[1] : new Date().toISOString().slice(0, 10);

  const office =
    options.offices.find((o) => new RegExp(`\\b${o.replace(/\s+/g, '\\s+')}\\b`, 'i').test(text)) ?? 'Pompano Beach';
  const department =
    options.departments.find((d) => new RegExp(`\\b${d.replace(/\s+/g, '\\s+')}\\b`, 'i').test(text)) ?? 'Civil';

  let licenseBundle: OnboardLicenseBundle = 'StandardAndPhone';
  if (/\bbusiness\s+basic\b|\bmobile[- ]only\b|\bcloud[- ]only\b/i.test(text)) {
    licenseBundle = 'BusinessBasic';
  } else if (/\bno\s+teams\s+phone\b|\bbusiness\s+standard\s+only\b/i.test(text)) {
    licenseBundle = 'BusinessStandard';
  }

  let supervisorAlias = '';
  const supMatch = text.match(/\b(?:Supervisor|Manager|Reports\s+to)\s*:\s*([A-Za-z\s.]+?)(?:[.,;\n]|$)/i);
  if (supMatch) {
    const target = supMatch[1].trim().toLowerCase();
    const hit = directory.find(
      (u) => u.displayName.toLowerCase() === target || u.alias.toLowerCase() === target || u.mail.toLowerCase().startsWith(target),
    );
    if (hit) supervisorAlias = hit.alias;
  }
  if (!supervisorAlias) {
    for (const u of directory) {
      if (new RegExp(`\\b${u.displayName.replace(/\s+/g, '\\s+')}\\b`, 'i').test(text)) {
        supervisorAlias = u.alias;
        break;
      }
    }
  }

  const cellMatch = text.match(/\b(?:cell(?:\s+phone)?|mobile)\s*:?\s*(\+?1?[-.\s(]*\d{3}[-.\s)]*\d{3}[-.\s]*\d{4})/i);
  const cellPhone = cellMatch ? formatCellPhoneDot(cellMatch[1]) : '';

  const cityPhones = options.phones.unassigned.filter((p) => p.city.toLowerCase() === office.toLowerCase());
  const teamsPhoneNumber =
    licenseBundle === 'StandardAndPhone'
      ? (cityPhones[0]?.telephoneNumber ?? options.phones.unassigned[0]?.telephoneNumber ?? '')
      : '';

  const auto = computeAutoGroups(office, department, options.m365Groups, options.distributionLists);
  return {
    firstName,
    middleName,
    lastName,
    title,
    certificationAcronyms,
    startDate,
    office,
    department,
    licenseBundle,
    supervisorAlias,
    cellPhone,
    teamsPhoneNumber,
    m365Groups: auto.m365,
    notes,
  };
}

export async function extractOnboardFieldsWithGemini(
  apiKey: string,
  text: string,
  directory: EntraUser[],
  options: OnboardOptionsResponse,
): Promise<OnboardQuickFillResult> {
  const { GoogleGenAI, Type } = await import('@google/genai');
  const ai = new GoogleGenAI({ apiKey });
  const supList = directory.slice(0, 200).map((u) => `${u.alias} (${u.displayName} - ${u.department})`).join('; ');
  const response = await ai.models.generateContent({
    model: 'gemini-2.5-flash',
    contents:
      `Offices: ${options.offices.join(', ')}\n` +
      `Departments: ${options.departments.join(', ')}\n` +
      `Supervisors: ${supList}\n\n` +
      `New Hire Ticket:\n"""\n${text}\n"""`,
    config: {
      temperature: 0,
      responseMimeType: 'application/json',
      responseSchema: {
        type: Type.OBJECT,
        properties: {
          firstName: { type: Type.STRING },
          middleName: { type: Type.STRING },
          lastName: { type: Type.STRING },
          title: { type: Type.STRING },
          certificationAcronyms: { type: Type.STRING },
          startDate: { type: Type.STRING },
          office: { type: Type.STRING },
          department: { type: Type.STRING },
          licenseBundle: { type: Type.STRING, enum: ['StandardAndPhone', 'BusinessStandard', 'BusinessBasic'] },
          supervisorAlias: { type: Type.STRING },
          cellPhone: { type: Type.STRING },
        },
        required: [
          'firstName',
          'middleName',
          'lastName',
          'title',
          'certificationAcronyms',
          'startDate',
          'office',
          'department',
          'licenseBundle',
          'supervisorAlias',
          'cellPhone',
        ],
      },
    },
  });
  const parsed = JSON.parse(response.text || '{}') as Partial<OnboardQuickFillResult>;
  const local = extractOnboardFieldsLocally(text, directory, options);
  const office = options.offices.includes(parsed.office ?? '') ? (parsed.office as string) : local.office;
  const department = options.departments.includes(parsed.department ?? '') ? (parsed.department as string) : local.department;
  const licenseBundle = parsed.licenseBundle ?? local.licenseBundle;
  const cityPhones = options.phones.unassigned.filter((p) => p.city.toLowerCase() === office.toLowerCase());
  const auto = computeAutoGroups(office, department, options.m365Groups, options.distributionLists);

  return {
    firstName: stripNameChars(parsed.firstName || local.firstName),
    middleName: stripNameChars(parsed.middleName ?? local.middleName),
    lastName: stripNameChars(parsed.lastName || local.lastName),
    title: (parsed.title || local.title).trim(),
    certificationAcronyms: (parsed.certificationAcronyms ?? local.certificationAcronyms).trim(),
    startDate: parsed.startDate || local.startDate,
    office,
    department,
    licenseBundle,
    supervisorAlias: parsed.supervisorAlias || local.supervisorAlias,
    cellPhone: formatCellPhoneDot(parsed.cellPhone || local.cellPhone),
    teamsPhoneNumber:
      licenseBundle === 'StandardAndPhone'
        ? (cityPhones[0]?.telephoneNumber ?? options.phones.unassigned[0]?.telephoneNumber ?? '')
        : '',
    m365Groups: auto.m365,
    notes: [],
  };
}

/* ========================================================================== */
/*  Sub-components                                                            */
/* ========================================================================== */

function CardSection({
  title,
  icon,
  badge,
  children,
}: {
  title: string;
  icon: ReactNode;
  badge?: ReactNode;
  children: ReactNode;
}) {
  return (
    <section className="rounded-lg border border-gray-200 bg-white p-4 shadow-sm">
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2.5">
          <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-md bg-[#4C4256] text-white">
            {icon}
          </span>
          <h3 className="text-sm font-semibold text-[#4C4256]">{title}</h3>
        </div>
        {badge && <div className="flex flex-wrap items-center gap-1.5">{badge}</div>}
      </div>
      {children}
    </section>
  );
}

function SearchableChecklist({
  label,
  options,
  selected,
  onChange,
}: {
  label: string;
  options: OnboardGroupOption[];
  selected: string[];
  onChange: (next: string[]) => void;
}) {
  const [query, setQuery] = useState('');
  const filtered = useMemo(() => {
    const q = query.trim().toLowerCase();
    if (!q) return options;
    return options.filter((o) => `${o.displayName} ${o.mail}`.toLowerCase().includes(q));
  }, [options, query]);

  const toggle = (name: string) => {
    if (selected.includes(name)) {
      onChange(selected.filter((x) => x !== name));
    } else {
      onChange([...selected, name]);
    }
  };

  return (
    <div className="rounded-lg border border-gray-200 bg-gray-50/60 p-3">
      <div className="mb-2 flex items-center justify-between gap-2">
        <span className="text-xs font-semibold uppercase tracking-wide text-[#4C4256]">{label}</span>
        <span className="rounded-full bg-[#327864]/15 px-2 py-0.5 text-[11px] font-semibold text-[#327864]">
          {selected.length} / {options.length} selected
        </span>
      </div>

      {selected.length > 0 && (
        <div className="mb-2 flex flex-wrap gap-1">
          {selected.map((name) => (
            <span
              key={name}
              className="inline-flex items-center gap-1 rounded-full border border-[#327864]/30 bg-[#327864]/10 py-0.5 pl-2.5 pr-1 text-xs font-medium text-[#327864]"
            >
              {name}
              <button
                type="button"
                onClick={() => toggle(name)}
                aria-label={`Remove ${name}`}
                className="rounded-full p-0.5 hover:bg-[#327864]/20"
              >
                <X className="h-3 w-3" />
              </button>
            </span>
          ))}
        </div>
      )}

      <div className="relative mb-2">
        <Search className="pointer-events-none absolute left-2.5 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-gray-400" />
        <input
          type="text"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
          placeholder={`Filter ${label.toLowerCase()}…`}
          className="w-full rounded-md border border-gray-300 bg-white py-1.5 pl-8 pr-3 text-xs text-[#1f1b24] placeholder:text-gray-400 focus:border-[#327864] focus:outline-none"
        />
      </div>

      <div className="max-h-36 space-y-1 overflow-y-auto rounded border border-gray-200 bg-white p-2">
        {filtered.length === 0 ? (
          <p className="py-2 text-center text-xs text-gray-400">No matches</p>
        ) : (
          filtered.map((opt) => {
            const checked = selected.includes(opt.displayName);
            return (
              <label
                key={opt.id}
                className={`flex cursor-pointer items-center justify-between gap-2 rounded px-2 py-1 text-xs transition ${
                  checked ? 'bg-[#327864]/10 font-semibold text-[#1f1b24]' : 'hover:bg-gray-50 text-gray-700'
                }`}
              >
                <span className="flex items-center gap-2 truncate">
                  <input
                    type="checkbox"
                    checked={checked}
                    onChange={() => toggle(opt.displayName)}
                    className="h-3.5 w-3.5 rounded border-gray-300 accent-[#327864]"
                  />
                  <span className="truncate">{opt.displayName}</span>
                </span>
                {opt.mail && <span className="shrink-0 text-[10.5px] text-gray-400">{opt.mail}</span>}
              </label>
            );
          })
        )}
      </div>
    </div>
  );
}

/* ========================================================================== */
/*  Main Onboard New Hire Panel                                               */
/* ========================================================================== */

export interface KeithOnboardPanelProps {
  directory: EntraUser[];
  directorySyncing: boolean;
  onRefreshDirectory: () => Promise<void>;
  submittedBy: string;
  runMode: OffboardRunMode;
  geminiApiKey: string;
}

export default function KeithOnboardPanel({
  directory,
  directorySyncing,
  onRefreshDirectory,
  submittedBy,
  runMode,
  geminiApiKey,
}: KeithOnboardPanelProps) {
  const uid = useId();
  const [options, setOptions] = useState<OnboardOptionsResponse>(FALLBACK_ONBOARD_OPTIONS);
  const [syncingOptions, setSyncingOptions] = useState(false);
  const [optionsLive, setOptionsLive] = useState(false);

  // Quick-Fill state
  const [qfOpen, setQfOpen] = useState(false);
  const [qfText, setQfText] = useState('');
  const [qfBusy, setQfBusy] = useState(false);
  const [qfDoneSource, setQfDoneSource] = useState<'idle' | 'gemini' | 'local'>('idle');

  // Q1. Identity, Alias & Password
  const [firstName, setFirstName] = useState('');
  const [middleName, setMiddleName] = useState('');
  const [lastName, setLastName] = useState('');
  const [aliasOverride, setAliasOverride] = useState('');
  const [aliasTouched, setAliasTouched] = useState(false);
  const [aliasCheck, setAliasCheck] = useState<{
    status: 'idle' | 'checking' | 'done';
    result?: AliasValidationResponse & { source: 'live' | 'directory-fallback' };
  }>({ status: 'idle' });
  const [tempPassword, setTempPassword] = useState(() => generateKeithTempPassword());

  // Q2. License Tier & DQ Purchase
  const [licenseBundle, setLicenseBundle] = useState<OnboardLicenseBundle>('StandardAndPhone');
  const [forceDqLicensePurchase, setForceDqLicensePurchase] = useState(false);

  // Q3. Role, Office, Department, Supervisor & KnowBe4
  const [title, setTitle] = useState('');
  const [certificationAcronyms, setCertificationAcronyms] = useState('');
  const [office, setOffice] = useState('Pompano Beach');
  const [startDate, setStartDate] = useState(() => new Date().toISOString().slice(0, 10));
  const [department, setDepartment] = useState('Civil');
  const [supervisorAlias, setSupervisorAlias] = useState('');
  const [supervisorQuery, setSupervisorQuery] = useState('');
  const [supervisorOpen, setSupervisorOpen] = useState(false);
  const [excludeFromKnowBe4, setExcludeFromKnowBe4] = useState(false);

  // Q4. Teams Phone & Cell Phone
  const [teamsPhoneNumber, setTeamsPhoneNumber] = useState(
    FALLBACK_ONBOARD_OPTIONS.phones.unassigned[0]?.telephoneNumber ?? '',
  );
  const [phoneQuery, setPhoneQuery] = useState('');
  const [cellPhone, setCellPhone] = useState('');

  // Q5. Groups, DLs, Shared Mailboxes & No MFA Staging
  const [selectedM365Groups, setSelectedM365Groups] = useState<string[]>(() =>
    computeAutoGroups('Pompano Beach', 'Civil', FALLBACK_ONBOARD_OPTIONS.m365Groups, FALLBACK_ONBOARD_OPTIONS.distributionLists).m365,
  );
  const [selectedDLs, setSelectedDLs] = useState<string[]>(() =>
    computeAutoGroups('Pompano Beach', 'Civil', FALLBACK_ONBOARD_OPTIONS.m365Groups, FALLBACK_ONBOARD_OPTIONS.distributionLists).dls,
  );
  const [selectedSharedMailboxes, setSelectedSharedMailboxes] = useState<string[]>([]);
  const [activatingMfaEmail, setActivatingMfaEmail] = useState<string | null>(null);

  // Q6. Execution Mode & Jobs
  const [executionMode, setExecutionMode] = useState<'Immediate' | 'Scheduled'>('Immediate');
  const [scheduledTime, setScheduledTime] = useState('');
  const [submitting, setSubmitting] = useState(false);
  const [confirmOpen, setConfirmOpen] = useState(false);
  const [banner, setBanner] = useState<{ tone: 'success' | 'error' | 'info'; text: string } | null>(null);
  const [jobs, setJobs] = useState<OnboardJob[]>(() => loadOnboardJobs());
  const [copiedKey, setCopiedKey] = useState<'none' | 'script' | 'json' | 'html'>('none');

  useEffect(() => saveOnboardJobs(jobs), [jobs]);

  const loadLiveOptions = async (refresh: boolean) => {
    setSyncingOptions(true);
    try {
      const live = await fetchKeithOnboardOptions(refresh);
      setOptions(live);
      setOptionsLive(true);
      if (refresh) {
        await onRefreshDirectory();
        setBanner({
          tone: 'success',
          text: `Synced M365 & Teams options (${live.phones.unassigned.length} unassigned phones, ${live.m365Groups.length} M365 groups, ${live.sharedMailboxes.length} shared mailboxes).`,
        });
      }
    } catch {
      /* keep current/fallback options */
    } finally {
      setSyncingOptions(false);
    }
  };

  useEffect(() => {
    void loadLiveOptions(false);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Auto-precheck M365 Groups & DLs whenever Office, Department, or loaded group options change.
  useEffect(() => {
    const auto = computeAutoGroups(office, department, options.m365Groups, options.distributionLists);
    setSelectedM365Groups(auto.m365);
    setSelectedDLs(auto.dls);
  }, [office, department, options.m365Groups, options.distributionLists]);

  // Derived Q1 values
  const displayName = useMemo(() => buildDisplayName(firstName, middleName, lastName), [firstName, middleName, lastName]);
  const generatedAlias = useMemo(() => buildDefaultAlias(firstName, lastName), [firstName, lastName]);
  const effectiveAlias = aliasTouched ? stripNonAlphaNum(aliasOverride).toLowerCase() : generatedAlias;
  const effectiveEmail = effectiveAlias ? `${effectiveAlias}@keithteam.com` : '';

  // Debounced Live Alias Check
  const aliasTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const triggerAliasCheck = async (targetAlias = effectiveAlias) => {
    const clean = stripNonAlphaNum(targetAlias).toLowerCase();
    if (!clean) {
      setAliasCheck({ status: 'idle' });
      return;
    }
    setAliasCheck({ status: 'checking' });
    const result = await validateKeithAlias(clean, directory);
    setAliasCheck({ status: 'done', result });
  };

  useEffect(() => {
    if (aliasTimerRef.current) clearTimeout(aliasTimerRef.current);
    if (!effectiveAlias) {
      setAliasCheck({ status: 'idle' });
      return;
    }
    aliasTimerRef.current = setTimeout(() => {
      void triggerAliasCheck(effectiveAlias);
    }, 300);
    return () => {
      if (aliasTimerRef.current) clearTimeout(aliasTimerRef.current);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [effectiveAlias, directory]);

  // Password validation (8-16 characters)
  const passwordValid = isValidKeithTempPassword(tempPassword);

  // License availability & Out-of-Stock detection
  const bundleAvailableCount = options.licenses.bundles[licenseBundle]?.available ?? 0;
  const licenseOutOfStock = bundleAvailableCount <= 0;
  const showDqLicenseBanner = licenseOutOfStock || forceDqLicensePurchase;

  // Supervisor lookup
  const supervisor = useMemo(
    () => directory.find((u) => u.alias.toLowerCase() === supervisorAlias.toLowerCase()),
    [directory, supervisorAlias],
  );
  const filteredSupervisors = useMemo(() => {
    const q = supervisorQuery.trim().toLowerCase();
    if (!q) return directory.slice(0, 60);
    return directory.filter((u) => `${u.displayName} ${u.alias} ${u.mail} ${u.jobTitle} ${u.department}`.toLowerCase().includes(q));
  }, [directory, supervisorQuery]);

  // Teams Phone validation against `phones.assigned` & `phones.unassigned`
  const normalizedPhone = useMemo(() => normalizeE164Phone(teamsPhoneNumber), [teamsPhoneNumber]);
  const assignedCollision = useMemo(
    () =>
      normalizedPhone
        ? options.phones.assigned.find((p) => normalizeE164Phone(p.telephoneNumber) === normalizedPhone)
        : undefined,
    [options.phones.assigned, normalizedPhone],
  );
  const filteredUnassignedPhones = useMemo(() => {
    const q = phoneQuery.trim().toLowerCase();
    if (!q) return options.phones.unassigned;
    return options.phones.unassigned.filter((p) => `${p.formatted} ${p.city} ${p.telephoneNumber}`.toLowerCase().includes(q));
  }, [options.phones.unassigned, phoneQuery]);

  const targetOu =
    licenseBundle === 'BusinessBasic'
      ? 'Cloud-Only (Entra ID / New-MgUser)'
      : excludeFromKnowBe4
        ? 'OU=KB4 Exclusions,DC=kaai,DC=local'
        : 'OU=Users (Sync),DC=kaai,DC=local';

  const payload: OnboardPayload = useMemo(
    () => ({
      operation: 'OnboardUser',
      firstName,
      middleName,
      lastName,
      displayName,
      alias: effectiveAlias,
      email: effectiveEmail,
      tempPassword,
      licenseBundle,
      forceDqLicensePurchase,
      licenseOutOfStock,
      title: title.trim(),
      certificationAcronyms: certificationAcronyms.trim(),
      office,
      startDate,
      department,
      supervisorAlias: supervisor?.alias ?? supervisorAlias,
      supervisorName: supervisor?.displayName ?? '',
      supervisorEmail: supervisor?.mail ?? '',
      excludeFromKnowBe4,
      targetOu,
      teamsPhoneNumber: licenseBundle === 'StandardAndPhone' ? normalizedPhone : '',
      cellPhone: cellPhone.trim(),
      m365Groups: selectedM365Groups,
      distributionLists: selectedDLs,
      sharedMailboxes: selectedSharedMailboxes,
      addToNoMfaGroup: true,
      noMfaGroupId: KEITH_NO_MFA_GROUP_ID,
      executionMode,
      scheduledTime: executionMode === 'Scheduled' ? scheduledTime : '',
      submittedBy,
    }),
    [
      firstName,
      middleName,
      lastName,
      displayName,
      effectiveAlias,
      effectiveEmail,
      tempPassword,
      licenseBundle,
      forceDqLicensePurchase,
      licenseOutOfStock,
      title,
      certificationAcronyms,
      office,
      startDate,
      department,
      supervisor,
      supervisorAlias,
      excludeFromKnowBe4,
      targetOu,
      normalizedPhone,
      cellPhone,
      selectedM365Groups,
      selectedDLs,
      selectedSharedMailboxes,
      executionMode,
      scheduledTime,
      submittedBy,
    ],
  );

  // Validation blockers
  const blockers = useMemo(() => {
    const b: string[] = [];
    if (!firstName.trim() || !lastName.trim()) b.push('Q1 — Enter First Name and Last Name.');
    if (!effectiveAlias) b.push('Q1 — Email Alias is required.');
    if (aliasCheck.status === 'done' && aliasCheck.result && !aliasCheck.result.available) {
      b.push(`Q1 — Alias "${effectiveAlias}" already exists in AD/M365.`);
    }
    if (!passwordValid) b.push('Q1 — Temporary Password must be 8–16 characters.');
    if (!title.trim()) b.push('Q3 — Enter the new hire Job Title.');
    if (licenseBundle === 'StandardAndPhone') {
      if (!normalizedPhone) b.push('Q4 — Select or enter a Teams Phone Number.');
      if (assignedCollision) b.push(`Q4 — Phone ${normalizedPhone} is already assigned.`);
    }
    if (executionMode === 'Scheduled') {
      if (!scheduledTime) b.push('Q6 — Choose a scheduled execution date & time.');
      else if (new Date(scheduledTime).getTime() <= Date.now()) b.push('Q6 — Scheduled time must be in the future.');
    }
    return b;
  }, [
    firstName,
    lastName,
    effectiveAlias,
    aliasCheck,
    passwordValid,
    title,
    licenseBundle,
    normalizedPhone,
    assignedCollision,
    executionMode,
    scheduledTime,
  ]);

  const dqEmailHtml = useMemo(() => buildDqOnboardEmailHtml(payload), [payload]);
  const dqSummaryText = useMemo(() => buildDqCopyPasteSummary(payload), [payload]);
  const payloadJson = useMemo(() => JSON.stringify(payload, null, 2), [payload]);

  const copyToClipboard = async (key: 'script' | 'json' | 'html', value: string) => {
    try {
      await navigator.clipboard.writeText(value);
      setCopiedKey(key);
      setTimeout(() => setCopiedKey('none'), 1800);
    } catch {
      /* ignore */
    }
  };

  // AI Quick-Fill handler
  const runQuickFill = async () => {
    if (!qfText.trim()) return;
    setQfBusy(true);
    try {
      let res: OnboardQuickFillResult;
      if (geminiApiKey) {
        try {
          res = await extractOnboardFieldsWithGemini(geminiApiKey, qfText, directory, options);
          setQfDoneSource('gemini');
        } catch {
          res = extractOnboardFieldsLocally(qfText, directory, options);
          setQfDoneSource('local');
        }
      } else {
        res = extractOnboardFieldsLocally(qfText, directory, options);
        setQfDoneSource('local');
      }
      setFirstName(res.firstName);
      setMiddleName(res.middleName);
      setLastName(res.lastName);
      setAliasTouched(false);
      setTitle(res.title);
      setCertificationAcronyms(res.certificationAcronyms);
      setStartDate(res.startDate);
      setOffice(res.office);
      setDepartment(res.department);
      setLicenseBundle(res.licenseBundle);
      setSupervisorAlias(res.supervisorAlias);
      setCellPhone(res.cellPhone);
      if (res.teamsPhoneNumber) setTeamsPhoneNumber(res.teamsPhoneNumber);
      setSelectedM365Groups(res.m365Groups);
    } finally {
      setQfBusy(false);
    }
  };

  // Activate MFA (Remove from No MFA group)
  const handleActivateMfa = async (user: NoMfaStagingUser) => {
    setActivatingMfaEmail(user.email);
    setBanner(null);
    try {
      if (runMode === 'DryRun') {
        await new Promise((r) => setTimeout(r, 400));
        setOptions((prev) => ({
          ...prev,
          noMfaStagingUsers: prev.noMfaStagingUsers.filter((u) => u.email.toLowerCase() !== user.email.toLowerCase()),
        }));
        setBanner({
          tone: 'success',
          text: `[Dry-Run] Activated MFA for ${user.displayName} (${user.email}) — removed from No MFA group (${KEITH_NO_MFA_GROUP_ID}).`,
        });
        return;
      }
      const res = await postKeithOnboard({
        operation: 'ActivateMFA',
        email: user.email,
        alias: user.alias,
        submittedBy,
      });
      if (!res.ok) {
        setBanner({ tone: 'error', text: `Failed to activate MFA for ${user.email} (HTTP ${res.status}).` });
        return;
      }
      setOptions((prev) => ({
        ...prev,
        noMfaStagingUsers: prev.noMfaStagingUsers.filter((u) => u.email.toLowerCase() !== user.email.toLowerCase()),
      }));
      setBanner({
        tone: 'success',
        text: `Activated MFA for ${user.displayName} (${user.email}) on Keith-DC01 — removed from No MFA group.`,
      });
    } catch (err) {
      setBanner({
        tone: 'error',
        text: `Could not reach Keith-DC01 to activate MFA for ${user.email}: ${err instanceof Error ? err.message : String(err)}`,
      });
    } finally {
      setActivatingMfaEmail(null);
    }
  };

  // Submit Onboarding
  const executeOnboarding = async () => {
    setConfirmOpen(false);
    setSubmitting(true);
    setBanner(null);
    const jobId = `onb-${Date.now()}`;
    const isScheduled = executionMode === 'Scheduled';

    if (runMode === 'DryRun') {
      await new Promise((r) => setTimeout(r, 500));
      const newJob: OnboardJob = {
        id: jobId,
        createdAt: new Date().toISOString(),
        completedAt: isScheduled ? undefined : new Date().toISOString(),
        status: isScheduled ? 'Scheduled (Local Dry-Run)' : 'Completed',
        runMode,
        payload,
        resultSummary: isScheduled
          ? `Dry-Run scheduled for ${scheduledTime}`
          : 'Dry-Run simulation completed — no AD/M365 changes made.',
      };
      setJobs((prev) => [newJob, ...prev]);
      setSubmitting(false);
      setBanner({
        tone: 'success',
        text: isScheduled
          ? `[Dry-Run] Scheduled onboarding for ${payload.displayName} (${payload.email}).`
          : `[Dry-Run] Simulated onboarding for ${payload.displayName} (${payload.email}).`,
      });
      return;
    }

    try {
      const res = await postKeithOnboard(payload);
      if (!res.ok) {
        const failedJob: OnboardJob = {
          id: jobId,
          createdAt: new Date().toISOString(),
          completedAt: new Date().toISOString(),
          status: 'Failed',
          runMode,
          payload,
          resultSummary: `HTTP ${res.status}: ${res.text.slice(0, 160)}`,
        };
        setJobs((prev) => [failedJob, ...prev]);
        setBanner({
          tone: 'error',
          text: `Keith-DC01 returned HTTP ${res.status} for ${payload.displayName}: ${res.text.slice(0, 140)}`,
        });
        return;
      }
      const okJob: OnboardJob = {
        id: jobId,
        createdAt: new Date().toISOString(),
        completedAt: isScheduled ? undefined : new Date().toISOString(),
        status: isScheduled ? 'Scheduled on Keith-DC01' : 'Completed',
        runMode,
        payload,
        resultSummary: isScheduled
          ? `Registered Windows Scheduled Task on Keith-DC01 for ${scheduledTime}`
          : showDqLicenseBanner
            ? 'Created account, emailed helpdesk@dynamicquest.com for license purchase & armed 5-min watcher on Keith-DC01'
            : 'Completed AD/Entra creation, licensing, groups & emailed DQ checklist',
      };
      setJobs((prev) => [okJob, ...prev]);
      setBanner({
        tone: 'success',
        text: isScheduled
          ? `Scheduled onboarding for ${payload.displayName} on Keith-DC01 (${scheduledTime}).`
          : `Onboarded ${payload.displayName} (${payload.email}) on Keith-DC01 and sent MSP checklist to helpdesk@dynamicquest.com.`,
      });
    } catch (err) {
      const reason = err instanceof Error ? err.message : String(err);
      setBanner({ tone: 'error', text: `Could not reach Keith-DC01 /api/onboard: ${reason}` });
    } finally {
      setSubmitting(false);
    }
  };

  // Cancel Scheduled Onboarding Job
  const handleCancelJob = async (job: OnboardJob) => {
    if (job.status === 'Scheduled (Local Dry-Run)') {
      setJobs((prev) => prev.filter((j) => j.id !== job.id));
      return;
    }
    setJobs((prev) => prev.map((j) => (j.id === job.id ? { ...j, status: 'Cancelling on Keith-DC01' } : j)));
    try {
      const res = await postKeithOnboard({
        operation: 'CancelScheduled',
        action: 'CancelScheduled',
        alias: job.payload.alias,
        email: job.payload.email,
        scheduledTime: job.payload.scheduledTime,
        submittedBy,
      });
      if (!res.ok) {
        setJobs((prev) =>
          prev.map((j) =>
            j.id === job.id ? { ...j, status: 'Scheduled on Keith-DC01', resultSummary: `Cancel failed (HTTP ${res.status})` } : j,
          ),
        );
        return;
      }
      setJobs((prev) =>
        prev.map((j) =>
          j.id === job.id
            ? { ...j, status: 'Cancelled on Keith-DC01', completedAt: new Date().toISOString(), resultSummary: `Cancelled by ${submittedBy}` }
            : j,
        ),
      );
    } catch (err) {
      setJobs((prev) =>
        prev.map((j) =>
          j.id === job.id
            ? { ...j, status: 'Scheduled on Keith-DC01', resultSummary: `Cancel failed: ${err instanceof Error ? err.message : String(err)}` }
            : j,
        ),
      );
    }
  };

  return (
    <div className="flex min-h-0 flex-1 flex-col overflow-y-auto bg-gray-50/60 lg:overflow-hidden" data-testid="onboard-panel">
      {/* Top Bar: AI Quick-Fill + Live Sync M365 & Teams */}
      <div className="shrink-0 space-y-2 px-6 pt-3">
        <div className="flex flex-wrap items-center justify-between gap-2 rounded-lg border border-[#327864]/25 bg-white px-4 py-2 shadow-sm">
          <div className="flex flex-wrap items-center gap-2 text-xs">
            <span className="inline-flex items-center gap-1 rounded-full bg-[#327864]/10 px-2.5 py-0.5 font-semibold text-[#327864]">
              <ServerCog className="h-3.5 w-3.5" />
              {optionsLive ? 'Keith-DC01 Live M365 & Teams Data' : 'M365 & Teams Snapshot'}
            </span>
            <span className="text-gray-600">
              Directory: <strong>{directory.length}</strong> active employees · Unassigned Phones:{' '}
              <strong>{options.phones.unassigned.length}</strong> · M365 Groups: <strong>{options.m365Groups.length}</strong> · DLs:{' '}
              <strong>{options.distributionLists.length}</strong> · Shared Mailboxes:{' '}
              <strong>{options.sharedMailboxes.length}</strong>
            </span>
          </div>
          <button
            type="button"
            onClick={() => void loadLiveOptions(true)}
            disabled={syncingOptions || directorySyncing}
            data-testid="sync-m365-teams-button"
            className="inline-flex items-center gap-1.5 rounded-md border border-[#327864]/40 bg-[#327864]/10 px-3 py-1 text-xs font-semibold text-[#327864] transition hover:bg-[#327864]/20 disabled:cursor-wait disabled:opacity-60"
          >
            <RotateCcw className={`h-3.5 w-3.5 ${syncingOptions || directorySyncing ? 'animate-spin' : ''}`} />
            Sync M365 &amp; Teams
          </button>
        </div>

        {/* Collapsible AI Quick-Fill from New Hire Ticket / HR Form */}
        <section className="overflow-hidden rounded-lg border border-[#4C4256]/20 bg-white shadow-sm">
          <button
            type="button"
            onClick={() => setQfOpen((o) => !o)}
            aria-expanded={qfOpen}
            className="flex w-full items-center justify-between gap-3 bg-gradient-to-r from-[#4C4256]/[0.06] to-[#327864]/[0.08] px-4 py-2 text-left hover:from-[#4C4256]/10 hover:to-[#327864]/10"
          >
            <span className="flex items-center gap-2">
              <Sparkles className="h-4 w-4 text-[#327864]" />
              <span className="text-sm font-semibold text-[#4C4256]">AI Quick-Fill from New Hire Ticket / HR Form</span>
              <span className="rounded-full bg-[#327864]/15 px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide text-[#327864]">
                {geminiApiKey ? 'Gemini 2.5 Flash' : 'Smart Ticket Parser'}
              </span>
            </span>
            <ChevronDown className={`h-4 w-4 text-[#4C4256] transition ${qfOpen ? 'rotate-180' : ''}`} />
          </button>
          {qfOpen && (
            <div className="space-y-2.5 border-t border-gray-100 px-4 py-3">
              <textarea
                rows={2}
                value={qfText}
                onChange={(e) => setQfText(e.target.value)}
                placeholder="Paste HR New Hire SAR / Ticket text (Name, Title, Certs, Start Date, Office, Department, Supervisor, Phone)…"
                className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
              />
              <div className="flex flex-wrap items-center gap-2">
                <button
                  type="button"
                  onClick={() => setQfText(KEITH_SAMPLE_ONBOARD_TICKET)}
                  className="inline-flex items-center gap-1.5 rounded-md border border-gray-300 bg-white px-3 py-1.5 text-xs font-medium text-[#4C4256] hover:bg-gray-50"
                >
                  <FileText className="h-3.5 w-3.5" /> Load Sample New Hire Ticket
                </button>
                <button
                  type="button"
                  onClick={() => void runQuickFill()}
                  disabled={qfBusy || !qfText.trim()}
                  className="inline-flex items-center gap-1.5 rounded-md bg-[#4C4256] px-3 py-1.5 text-xs font-semibold text-white hover:bg-[#3d3546] disabled:opacity-60"
                >
                  {qfBusy ? <LoaderCircle className="h-3.5 w-3.5 animate-spin" /> : <WandSparkles className="h-3.5 w-3.5" />}
                  Extract &amp; Auto-Fill
                </button>
                {qfText && (
                  <button
                    type="button"
                    onClick={() => {
                      setQfText('');
                      setQfDoneSource('idle');
                    }}
                    className="inline-flex items-center gap-1 rounded-md px-2 py-1 text-xs text-gray-500 hover:text-gray-700"
                  >
                    <Eraser className="h-3.5 w-3.5" /> Clear
                  </button>
                )}
                {qfDoneSource !== 'idle' && (
                  <span className="inline-flex items-center gap-1 text-xs font-semibold text-[#327864]">
                    <Check className="h-3.5 w-3.5" /> Populated Q1–Q5 from ticket ({qfDoneSource}).
                  </span>
                )}
              </div>
            </div>
          )}
        </section>
      </div>

      {/* Main 2-Column Responsive Layout */}
      <div className="grid grid-cols-1 lg:min-h-0 lg:flex-1 lg:grid-cols-5 lg:grid-rows-[minmax(0,1fr)]">
        {/* ======================= LEFT COLUMN: Q1 – Q6 ======================= */}
        <div className="space-y-4 px-6 py-4 lg:col-span-3 lg:overflow-y-auto">
          {/* ---------------- Q1: Identity, Alias Validator & Temp Password ---------------- */}
          <CardSection
            title="1. New Hire Identity, Alias Validator & Temporary Password"
            icon={<UserPlus className="h-4 w-4" />}
            badge={
              effectiveAlias ? (
                aliasCheck.status === 'checking' ? (
                  <span className="inline-flex items-center gap-1 rounded-full bg-gray-100 px-2.5 py-0.5 text-[11px] font-medium text-gray-600">
                    <LoaderCircle className="h-3 w-3 animate-spin" /> Checking AD &amp; M365…
                  </span>
                ) : aliasCheck.result?.available ? (
                  <span
                    className="inline-flex items-center gap-1 rounded-full bg-[#327864]/15 px-2.5 py-0.5 text-[11px] font-semibold text-[#327864] ring-1 ring-[#327864]/30"
                    data-testid="alias-available-badge"
                  >
                    <CircleCheck className="h-3.5 w-3.5" /> Available in AD &amp; M365
                  </span>
                ) : (
                  <span
                    className="inline-flex items-center gap-1 rounded-full bg-red-100 px-2.5 py-0.5 text-[11px] font-semibold text-red-700 ring-1 ring-red-300"
                    data-testid="alias-taken-badge"
                  >
                    <CircleX className="h-3.5 w-3.5" /> Alias Already Exists
                  </span>
                )
              ) : null
            }
          >
            <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
              <div>
                <label htmlFor={`${uid}-fn`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  First Name *
                </label>
                <input
                  id={`${uid}-fn`}
                  type="text"
                  value={firstName}
                  onChange={(e) => setFirstName(stripNameChars(e.target.value))}
                  placeholder="e.g. Marcus"
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
              <div>
                <label htmlFor={`${uid}-mn`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Middle Name <span className="font-normal normal-case text-gray-400">(optional)</span>
                </label>
                <input
                  id={`${uid}-mn`}
                  type="text"
                  value={middleName}
                  onChange={(e) => setMiddleName(stripNameChars(e.target.value))}
                  placeholder="e.g. A"
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
              <div>
                <label htmlFor={`${uid}-ln`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Last Name *
                </label>
                <input
                  id={`${uid}-ln`}
                  type="text"
                  value={lastName}
                  onChange={(e) => setLastName(stripNameChars(e.target.value))}
                  placeholder="e.g. Vance"
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
            </div>

            <div className="mt-3 grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Auto-Generated Display Name
                </label>
                <input
                  type="text"
                  readOnly
                  value={displayName}
                  placeholder="First Middle Last"
                  className="w-full rounded-md border border-gray-200 bg-gray-50 px-3 py-2 text-sm font-medium text-[#1f1b24]"
                />
              </div>
              <div>
                <label htmlFor={`${uid}-alias`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Email Alias (@keithteam.com)
                </label>
                <div className="flex gap-1.5">
                  <div className="relative flex-1">
                    <input
                      id={`${uid}-alias`}
                      type="text"
                      value={effectiveAlias}
                      onChange={(e) => {
                        setAliasOverride(stripNonAlphaNum(e.target.value).toLowerCase());
                        setAliasTouched(true);
                      }}
                      placeholder="mvance"
                      className="w-full rounded-md border border-gray-300 bg-white py-2 pl-3 pr-28 text-sm font-medium text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                    />
                    <span className="pointer-events-none absolute right-2.5 top-1/2 -translate-y-1/2 text-xs text-gray-400">
                      @keithteam.com
                    </span>
                  </div>
                  <button
                    type="button"
                    onClick={() => void triggerAliasCheck(effectiveAlias)}
                    disabled={!effectiveAlias || aliasCheck.status === 'checking'}
                    className="shrink-0 rounded-md border border-gray-300 bg-white px-2.5 py-2 text-xs font-semibold text-[#4C4256] hover:bg-gray-50 disabled:opacity-50"
                  >
                    Check
                  </button>
                </div>
              </div>
            </div>

            {/* Temporary Password */}
            <div className="mt-3 flex flex-col gap-2 sm:flex-row sm:items-end">
              <div className="flex-1">
                <label htmlFor={`${uid}-pwd`} className="mb-1 flex items-center justify-between text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  <span>Temporary Password (8–16 chars)</span>
                  <span
                    className={`rounded-full px-2 py-0.5 text-[10px] font-semibold ${
                      passwordValid ? 'bg-[#327864]/15 text-[#327864]' : 'bg-red-100 text-red-700'
                    }`}
                  >
                    {tempPassword.length} chars · {passwordValid ? 'Valid (8–16)' : '8–16 chars, same start/end digit'}
                  </span>
                </label>
                <input
                  id={`${uid}-pwd`}
                  type="text"
                  value={tempPassword}
                  onChange={(e) => setTempPassword(e.target.value)}
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 font-mono text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
              <button
                type="button"
                onClick={() => setTempPassword(generateKeithTempPassword())}
                className="inline-flex items-center gap-1.5 rounded-md bg-[#4C4256] px-3 py-2 text-xs font-semibold text-white hover:bg-[#3d3546]"
              >
                <KeyRound className="h-3.5 w-3.5" /> Generate Password
              </button>
            </div>
          </CardSection>

          {/* ---------------- Q2: License Tier & Dynamic Quest Out-of-Stock Automation ---------------- */}
          <CardSection
            title="2. License Tier & Dynamic Quest Out-of-Stock Automation"
            icon={<ShieldCheck className="h-4 w-4" />}
            badge={
              <span className="text-[11px] text-gray-500">
                Std: <strong>{options.licenses.businessStandard.available}</strong> · Phone:{' '}
                <strong>{options.licenses.teamsPhone.available}</strong> · Basic:{' '}
                <strong>{options.licenses.businessBasic.available}</strong> avail
              </span>
            }
          >
            <div className="space-y-2.5" role="radiogroup" aria-label="License Tier">
              {(
                [
                  {
                    value: 'StandardAndPhone' as const,
                    title: 'Standard & Phone System (AD + M365)',
                    subtitle:
                      'Default for PC Users: assigns Microsoft 365 Business Standard + Microsoft Teams Phone Standard, creates on-prem AD user in OU=Users (Sync), adds to DUO Users.',
                    available: options.licenses.bundles.StandardAndPhone.available,
                  },
                  {
                    value: 'BusinessStandard' as const,
                    title: 'Business Standard Only (AD + M365, No Teams Phone)',
                    subtitle:
                      'Assigns Microsoft 365 Business Standard, creates on-prem AD user in OU=Users (Sync), adds to DUO Users.',
                    available: options.licenses.bundles.BusinessStandard.available,
                  },
                  {
                    value: 'BusinessBasic' as const,
                    title: 'Business Basic (Mobile-Only / M365 Cloud-Only)',
                    subtitle:
                      'Assigns Microsoft 365 Business Basic and creates a Cloud-Only Entra ID user via New-MgUser — no on-prem AD account.',
                    available: options.licenses.bundles.BusinessBasic.available,
                  },
                ]
              ).map((tier) => {
                const active = licenseBundle === tier.value;
                const oos = tier.available <= 0;
                return (
                  <label
                    key={tier.value}
                    className={`flex cursor-pointer items-start justify-between gap-3 rounded-lg border p-3 transition ${
                      active
                        ? 'border-[#327864] bg-[#327864]/5 ring-1 ring-[#327864]/40'
                        : 'border-gray-200 bg-white hover:border-gray-300'
                    }`}
                  >
                    <div className="flex items-start gap-2.5">
                      <input
                        type="radio"
                        name={`${uid}-license-tier`}
                        value={tier.value}
                        checked={active}
                        onChange={() => setLicenseBundle(tier.value)}
                        className="mt-1 h-4 w-4 accent-[#327864]"
                      />
                      <div>
                        <p className="text-sm font-semibold text-[#1f1b24]">{tier.title}</p>
                        <p className="mt-0.5 text-xs text-gray-500">{tier.subtitle}</p>
                      </div>
                    </div>
                    <span
                      className={`shrink-0 rounded-full px-2.5 py-0.5 text-[11px] font-semibold ${
                        oos ? 'bg-red-100 text-red-700 ring-1 ring-red-300' : 'bg-[#327864]/15 text-[#327864]'
                      }`}
                    >
                      {oos ? '0 Available (Out of Stock)' : `${tier.available} Available`}
                    </span>
                  </label>
                );
              })}
            </div>

            {/* Out-of-Stock / DQ Purchase Request Check & Balance */}
            <div className="mt-3 border-t border-gray-100 pt-3">
              <label className="flex cursor-pointer items-center gap-2.5 text-xs font-semibold text-[#1f1b24]">
                <input
                  type="checkbox"
                  checked={forceDqLicensePurchase}
                  onChange={(e) => setForceDqLicensePurchase(e.target.checked)}
                  className="h-4 w-4 rounded border-gray-300 accent-amber-600"
                />
                Request Dynamic Quest (helpdesk@dynamicquest.com) to purchase &amp; assign license(s) from Microsoft
              </label>

              {showDqLicenseBanner && (
                <div
                  role="status"
                  data-testid="dq-license-purchase-callout"
                  className="mt-2.5 flex items-start gap-2.5 rounded-lg border border-amber-400 bg-amber-50 px-3.5 py-2.5 text-xs text-amber-950"
                >
                  <TriangleAlert className="mt-0.5 h-4 w-4 shrink-0 text-amber-600" />
                  <p>
                    <strong>Dynamic Quest License Purchase &amp; 5-Minute Watcher Armed:</strong>{' '}
                    <em>
                      Keith-DC01 will create the user account immediately, email{' '}
                      <code className="font-semibold">helpdesk@dynamicquest.com</code> from{' '}
                      <code className="font-semibold">IT@keithteam.com</code> to purchase &amp; assign the missing license(s)
                      from Microsoft, and run a 5-minute background watcher on Keith-DC01 to automatically finish Calendar,
                      Teams Phone, and Group setup once the license is detected.
                    </em>
                  </p>
                </div>
              )}
            </div>
          </CardSection>

          {/* ---------------- Q3: Role, Office, Department, Supervisor & KnowBe4 ---------------- */}
          <CardSection title="3. Role, Office, Department, Supervisor & KnowBe4" icon={<Building2 className="h-4 w-4" />}>
            <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
              <div>
                <label htmlFor={`${uid}-title`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Job Title *
                </label>
                <input
                  id={`${uid}-title`}
                  type="text"
                  value={title}
                  onChange={(e) => setTitle(e.target.value)}
                  placeholder="e.g. Senior Project Engineer"
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
              <div>
                <label htmlFor={`${uid}-certs`} className="mb-1 flex items-center gap-1 text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  <Award className="h-3.5 w-3.5 text-[#327864]" />
                  Certification Acronyms <span className="font-normal normal-case text-gray-400">(AD -Fax: PE, EI, PSM, PLA)</span>
                </label>
                <input
                  id={`${uid}-certs`}
                  type="text"
                  value={certificationAcronyms}
                  onChange={(e) => setCertificationAcronyms(e.target.value)}
                  placeholder="PE, EI, PSM, PLA"
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
            </div>

            <div className="mt-3 grid grid-cols-1 gap-3 sm:grid-cols-3">
              <div>
                <label htmlFor={`${uid}-office`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Office
                </label>
                <select
                  id={`${uid}-office`}
                  value={office}
                  onChange={(e) => setOffice(e.target.value)}
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                >
                  {options.offices.map((o) => (
                    <option key={o} value={o}>
                      {o}
                    </option>
                  ))}
                </select>
              </div>
              <div>
                <label htmlFor={`${uid}-dept`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Department
                </label>
                <select
                  id={`${uid}-dept`}
                  value={department}
                  onChange={(e) => setDepartment(e.target.value)}
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                >
                  {options.departments.map((d) => (
                    <option key={d} value={d}>
                      {d}
                    </option>
                  ))}
                </select>
              </div>
              <div>
                <label htmlFor={`${uid}-start`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Start Date
                </label>
                <input
                  id={`${uid}-start`}
                  type="date"
                  value={startDate}
                  onChange={(e) => setStartDate(e.target.value)}
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
              </div>
            </div>

            {/* Supervisor searchable dropdown */}
            <div className="mt-3">
              <label htmlFor={`${uid}-sup`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                Supervisor ({directory.length} active KEITH employees)
              </label>
              <div className="relative">
                <Search className="pointer-events-none absolute left-2.5 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                <input
                  id={`${uid}-sup`}
                  type="text"
                  value={supervisorOpen ? supervisorQuery : supervisor ? `${supervisor.displayName} (${supervisor.alias}) — ${supervisor.jobTitle}` : supervisorAlias}
                  onFocus={() => setSupervisorOpen(true)}
                  onBlur={() => setTimeout(() => setSupervisorOpen(false), 160)}
                  onChange={(e) => {
                    setSupervisorQuery(e.target.value);
                    setSupervisorOpen(true);
                  }}
                  placeholder="Search supervisor by name, alias, title, or department…"
                  className="w-full rounded-md border border-gray-300 bg-white py-2 pl-8 pr-8 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                />
                {supervisorAlias && !supervisorOpen && (
                  <button
                    type="button"
                    onClick={() => {
                      setSupervisorAlias('');
                      setSupervisorQuery('');
                    }}
                    className="absolute right-2 top-1/2 -translate-y-1/2 rounded p-0.5 text-gray-400 hover:bg-gray-100"
                    aria-label="Clear supervisor"
                  >
                    <X className="h-4 w-4" />
                  </button>
                )}
                {supervisorOpen && (
                  <ul className="absolute z-30 mt-1 max-h-52 w-full overflow-auto rounded-md border border-gray-200 bg-white py-1 text-xs shadow-lg">
                    {filteredSupervisors.length === 0 ? (
                      <li className="px-3 py-2 text-gray-400">No matching employees</li>
                    ) : (
                      filteredSupervisors.map((u) => (
                        <li
                          key={u.alias}
                          onMouseDown={(e) => e.preventDefault()}
                          onClick={() => {
                            setSupervisorAlias(u.alias);
                            setSupervisorQuery('');
                            setSupervisorOpen(false);
                          }}
                          className="cursor-pointer px-3 py-1.5 hover:bg-[#327864]/10"
                        >
                          <span className="font-semibold text-[#1f1b24]">{u.displayName}</span>{' '}
                          <span className="text-gray-500">({u.alias}) · {u.jobTitle} · {u.department}</span>
                        </li>
                      ))
                    )}
                  </ul>
                )}
              </div>
            </div>

            {/* KnowBe4 Exclusion Checkbox */}
            <div className="mt-3 flex flex-wrap items-center justify-between gap-2 rounded-md border border-gray-200 bg-gray-50 px-3 py-2">
              <label className="flex cursor-pointer items-center gap-2 text-xs font-semibold text-[#1f1b24]">
                <input
                  type="checkbox"
                  checked={excludeFromKnowBe4}
                  onChange={(e) => setExcludeFromKnowBe4(e.target.checked)}
                  className="h-4 w-4 rounded border-gray-300 accent-[#327864]"
                />
                Exclude from KnowBe4 (KB4)?
              </label>
              <span className="font-mono text-[11px] text-[#4C4256]">
                Target OU: <strong>{targetOu}</strong>
              </span>
            </div>
          </CardSection>

          {/* ---------------- Q4: Teams Phone Number & Cell Phone ---------------- */}
          <CardSection
            title="4. Teams Phone Number (31 Live Unassigned Numbers) & Cell Phone"
            icon={<PhoneCall className="h-4 w-4" />}
            badge={
              licenseBundle === 'StandardAndPhone' ? (
                assignedCollision ? (
                  <span className="inline-flex items-center gap-1 rounded-full bg-red-100 px-2.5 py-0.5 text-[11px] font-semibold text-red-700 ring-1 ring-red-300">
                    <CircleX className="h-3.5 w-3.5" /> Already Assigned ({assignedCollision.assignedTo || assignedCollision.assignedEmail || 'In Use'})
                  </span>
                ) : normalizedPhone ? (
                  <span className="inline-flex items-center gap-1 rounded-full bg-[#327864]/15 px-2.5 py-0.5 text-[11px] font-semibold text-[#327864] ring-1 ring-[#327864]/30">
                    <CircleCheck className="h-3.5 w-3.5" /> Phone Check: Good (Unassigned)
                  </span>
                ) : null
              ) : (
                <span className="rounded-full bg-gray-100 px-2.5 py-0.5 text-[11px] text-gray-500">
                  Teams Phone Not Included in Tier
                </span>
              )
            }
          >
            {licenseBundle === 'StandardAndPhone' ? (
              <div className="grid grid-cols-1 gap-3 sm:grid-cols-2">
                <div>
                  <label htmlFor={`${uid}-phone-pick`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                    Unassigned Operator Connect Numbers ({options.phones.unassigned.length})
                  </label>
                  <input
                    type="text"
                    value={phoneQuery}
                    onChange={(e) => setPhoneQuery(e.target.value)}
                    placeholder="Filter by city or area code (e.g. Pompano, 954)…"
                    className="mb-1.5 w-full rounded-md border border-gray-300 bg-white px-2.5 py-1.5 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  />
                  <select
                    id={`${uid}-phone-pick`}
                    value={teamsPhoneNumber}
                    onChange={(e) => setTeamsPhoneNumber(e.target.value)}
                    className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  >
                    <option value="">— Select an unassigned number —</option>
                    {filteredUnassignedPhones.map((p) => (
                      <option key={p.telephoneNumber} value={p.telephoneNumber}>
                        {p.formatted} — {p.city} ({p.telephoneNumber})
                      </option>
                    ))}
                  </select>
                </div>
                <div>
                  <label htmlFor={`${uid}-phone-manual`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                    Or Type / Override E.164 Number (+1...)
                  </label>
                  <div className="relative">
                    <Phone className="pointer-events-none absolute left-2.5 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                    <input
                      id={`${uid}-phone-manual`}
                      type="text"
                      value={teamsPhoneNumber}
                      onChange={(e) => setTeamsPhoneNumber(e.target.value)}
                      placeholder="+19547511874"
                      className="w-full rounded-md border border-gray-300 bg-white py-2 pl-8 pr-3 font-mono text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                    />
                  </div>
                  <p className="mt-1 text-[11px] text-gray-500">
                    Checked live against {options.phones.assigned.length} assigned KEITH numbers.
                  </p>
                </div>
              </div>
            ) : (
              <p className="rounded-md border border-dashed border-gray-200 bg-gray-50 px-3 py-2 text-xs text-gray-500">
                Teams Phone assignment is skipped because <strong>{licenseBundle}</strong> is selected in Q2.
              </p>
            )}

            <div className="mt-3">
              <label htmlFor={`${uid}-cell`} className="mb-1 flex items-center gap-1 text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                <Smartphone className="h-3.5 w-3.5 text-[#327864]" />
                Cell Phone Number <span className="font-normal normal-case text-gray-400">(auto-formats 954.xxx.xxxx on 10 digits)</span>
              </label>
              <input
                id={`${uid}-cell`}
                type="text"
                value={cellPhone}
                onChange={(e) => setCellPhone(formatCellPhoneDot(e.target.value))}
                placeholder="954.555.0192"
                className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-72"
              />
            </div>
          </CardSection>

          {/* ---------------- Q5: M365 Groups, DLs, Shared Mailboxes & No MFA Staging ---------------- */}
          <CardSection
            title="5. M365 Groups, Distribution Lists, Shared Mailboxes & No MFA Staging"
            icon={<Users className="h-4 w-4" />}
          >
            <p className="mb-3 rounded-md border border-[#327864]/25 bg-[#327864]/5 px-3 py-2 text-xs text-[#24584a]">
              <strong>Auto-Prechecked by Office ({office}) &amp; Department ({department}):</strong> Always includes{' '}
              <code>All Site Staff</code>, office group <code>{OFFICE_TO_M365_GROUP[office] || office}</code>, and matching{' '}
              <code>{department}</code> groups.
            </p>

            <div className="space-y-3">
              <SearchableChecklist
                label={`M365 Groups (${options.m365Groups.length})`}
                options={options.m365Groups}
                selected={selectedM365Groups}
                onChange={setSelectedM365Groups}
              />
              <SearchableChecklist
                label={`Distribution Lists (${options.distributionLists.length})`}
                options={options.distributionLists}
                selected={selectedDLs}
                onChange={setSelectedDLs}
              />
              <SearchableChecklist
                label={`Shared Mailboxes (${options.sharedMailboxes.length})`}
                options={options.sharedMailboxes}
                selected={selectedSharedMailboxes}
                onChange={setSelectedSharedMailboxes}
              />
            </div>

            {/* No MFA PC Setup Staging Panel (84a89bcb-0a34-43f8-abba-1bedd3429b7a) */}
            <div className="mt-4 rounded-lg border border-[#327864]/35 bg-[#327864]/5 p-3.5" data-testid="no-mfa-staging-panel">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="flex items-center gap-2">
                  <ShieldCheck className="h-4 w-4 text-[#327864]" />
                  <h4 className="text-xs font-bold uppercase tracking-wide text-[#24584a]">
                    &ldquo;No MFA&rdquo; PC Setup Staging Panel ({KEITH_NO_MFA_GROUP_ID})
                  </h4>
                </div>
                <span className="rounded-full bg-[#327864]/20 px-2 py-0.5 text-[10.5px] font-semibold text-[#24584a]">
                  {options.noMfaStagingUsers.length} New Hire(s) in Staging
                </span>
              </div>
              <p className="mt-1.5 text-xs text-[#24584a]">
                <strong>Policy Note:</strong> Every new hire is automatically added to the Entra ID <code>No MFA</code> group (
                <code>{KEITH_NO_MFA_GROUP_ID}</code>) during onboarding so Internal IT can sign in and set up their PC without
                MFA prompts. Once PC setup is complete, click <strong>Activate MFA (Remove from No MFA)</strong> below. (All
                permanent Crew 01–24, conference rooms, and service accounts are permanently excluded from this list.)
              </p>

              {options.noMfaStagingUsers.length === 0 ? (
                <p className="mt-2 rounded border border-[#327864]/20 bg-white/80 px-3 py-2 text-xs text-gray-600">
                  No pending new hires are currently waiting in the <code>No MFA</code> staging group.
                </p>
              ) : (
                <ul className="mt-2.5 divide-y divide-gray-100 rounded-md border border-gray-200 bg-white">
                  {options.noMfaStagingUsers.map((u) => {
                    const busy = activatingMfaEmail === u.email;
                    return (
                      <li key={u.email} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2 text-xs">
                        <div>
                          <span className="font-semibold text-[#1f1b24]">{u.displayName}</span>{' '}
                          <span className="text-gray-500">({u.email})</span>
                          {(u.title || u.department) && (
                            <span className="ml-1.5 text-[11px] text-gray-400">
                              · {[u.title, u.department].filter(Boolean).join(' · ')}
                            </span>
                          )}
                        </div>
                        <button
                          type="button"
                          onClick={() => void handleActivateMfa(u)}
                          disabled={busy}
                          className="inline-flex items-center gap-1 rounded-md bg-[#327864] px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-[#2a6654] disabled:opacity-60"
                        >
                          {busy ? <LoaderCircle className="h-3 w-3 animate-spin" /> : <UserCheck className="h-3 w-3" />}
                          Activate MFA (Remove from No MFA)
                        </button>
                      </li>
                    );
                  })}
                </ul>
              )}
            </div>
          </CardSection>

          {/* ---------------- Q6: Execution Mode & Scheduled Jobs ---------------- */}
          <CardSection title="6. Execution Mode (Immediate vs. Scheduled)" icon={<CalendarClock className="h-4 w-4" />}>
            <div className="flex flex-col gap-2 sm:flex-row">
              {(
                [
                  { value: 'Immediate' as const, label: 'Run Immediately', icon: <Zap className="h-4 w-4" /> },
                  { value: 'Scheduled' as const, label: 'Schedule Date & Time (Keith-DC01 Task)', icon: <CalendarClock className="h-4 w-4" /> },
                ]
              ).map((opt) => {
                const active = executionMode === opt.value;
                return (
                  <button
                    key={opt.value}
                    type="button"
                    onClick={() => setExecutionMode(opt.value)}
                    className={`flex flex-1 items-center justify-center gap-1.5 rounded-md border px-3 py-2 text-sm font-medium transition ${
                      active
                        ? 'border-[#327864] bg-[#327864]/10 text-[#327864]'
                        : 'border-gray-200 bg-white text-gray-600 hover:border-gray-300'
                    }`}
                  >
                    {opt.icon}
                    {opt.label}
                  </button>
                );
              })}
            </div>

            {executionMode === 'Scheduled' && (
              <div className="mt-3">
                <label htmlFor={`${uid}-sched`} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
                  Scheduled Execution Time (Keith-DC01 Windows Scheduled Task)
                </label>
                <input
                  id={`${uid}-sched`}
                  type="datetime-local"
                  value={scheduledTime}
                  onChange={(e) => setScheduledTime(e.target.value)}
                  className="w-full rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-72"
                />
              </div>
            )}

            {/* Scheduled & Recent Onboarding Jobs */}
            {jobs.length > 0 && (
              <div className="mt-4 border-t border-gray-100 pt-3">
                <div className="mb-2 flex items-center justify-between">
                  <span className="flex items-center gap-1.5 text-xs font-semibold text-[#4C4256]">
                    <History className="h-3.5 w-3.5" /> Scheduled &amp; Recent Onboarding Jobs ({jobs.length})
                  </span>
                  <button
                    type="button"
                    onClick={() =>
                      setJobs((prev) =>
                        prev.filter((j) => j.status === 'Scheduled (Local Dry-Run)' || j.status === 'Scheduled on Keith-DC01'),
                      )
                    }
                    className="text-[11px] text-gray-500 hover:text-gray-700"
                  >
                    Clear completed
                  </button>
                </div>
                <div className="space-y-1.5">
                  {jobs.map((j) => (
                    <div
                      key={j.id}
                      className="flex flex-wrap items-center justify-between gap-2 rounded-md border border-gray-200 bg-gray-50 px-3 py-2 text-xs"
                    >
                      <div>
                        <span className="font-semibold text-[#1f1b24]">{j.payload.displayName}</span>{' '}
                        <span className="text-gray-500">({j.payload.email})</span> ·{' '}
                        <span className="font-medium text-[#327864]">{j.status}</span>
                        {j.resultSummary && <p className="text-[11px] text-gray-500">{j.resultSummary}</p>}
                      </div>
                      {(j.status === 'Scheduled on Keith-DC01' || j.status === 'Scheduled (Local Dry-Run)') && (
                        <button
                          type="button"
                          onClick={() => void handleCancelJob(j)}
                          className="inline-flex items-center gap-1 rounded-md bg-red-600 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-red-700"
                        >
                          <CircleX className="h-3 w-3" /> Cancel
                        </button>
                      )}
                    </div>
                  ))}
                </div>
              </div>
            )}
          </CardSection>
        </div>

        {/* ======================= RIGHT COLUMN: LIVE PREVIEWS ======================= */}
        <aside className="space-y-4 px-6 pb-4 lg:col-span-2 lg:overflow-y-auto lg:py-4 lg:pl-0">
          {/* 1. Live DQ Handoff & License Email Preview */}
          <section className="overflow-hidden rounded-lg bg-[#1f1f1f] text-gray-200 shadow-md ring-1 ring-black/40">
            <div className="h-1" style={{ background: 'linear-gradient(90deg, #327864 0%, #4C4256 50%, #6264A7 100%)' }} />
            <div className="flex items-center justify-between gap-2 border-b border-white/10 px-4 py-2.5">
              <div className="flex items-center gap-2">
                <Mail className="h-4 w-4 text-[#7fd1b4]" />
                <h3 className="text-sm font-semibold text-white">Live DQ Handoff &amp; License Email Preview</h3>
              </div>
              <button
                type="button"
                onClick={() => void copyToClipboard('html', dqEmailHtml)}
                className="inline-flex items-center gap-1 rounded bg-white/10 px-2 py-1 text-[11px] font-medium text-gray-200 hover:bg-white/20"
              >
                {copiedKey === 'html' ? <Check className="h-3 w-3 text-[#7fd1b4]" /> : <Copy className="h-3 w-3" />}
                {copiedKey === 'html' ? 'Copied HTML' : 'Copy HTML'}
              </button>
            </div>
            <div className="p-3">
              <div
                className="rounded-md bg-white p-3.5 text-[#1f1b24] shadow-inner"
                dangerouslySetInnerHTML={{ __html: dqEmailHtml }}
              />
            </div>
          </section>

          {/* 2. DQ Copy-Paste Script Output Preview */}
          <section className="overflow-hidden rounded-lg border border-gray-200 bg-white shadow-sm">
            <div className="flex items-center justify-between gap-2 border-b border-gray-100 px-4 py-2.5">
              <div className="flex items-center gap-2">
                <Terminal className="h-4 w-4 text-[#4C4256]" />
                <h3 className="text-sm font-semibold text-[#4C4256]">DQ Copy-Paste Script Output Preview</h3>
              </div>
              <button
                type="button"
                onClick={() => void copyToClipboard('script', dqSummaryText)}
                className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-1 text-xs font-medium text-[#4C4256] hover:bg-gray-50"
              >
                {copiedKey === 'script' ? <Check className="h-3.5 w-3.5 text-[#327864]" /> : <ClipboardCopy className="h-3.5 w-3.5" />}
                {copiedKey === 'script' ? 'Copied!' : 'Copy Summary'}
              </button>
            </div>
            <pre className="max-h-60 overflow-auto whitespace-pre-wrap break-words bg-[#1e1e1e] px-4 py-3 font-mono text-[11px] leading-relaxed text-gray-200">
              {dqSummaryText}
            </pre>
          </section>

          {/* 3. JSON Payload Inspector */}
          <section className="overflow-hidden rounded-lg border border-gray-200 bg-white shadow-sm">
            <div className="flex items-center justify-between gap-2 border-b border-gray-100 px-4 py-2.5">
              <div className="flex items-center gap-2">
                <Braces className="h-4 w-4 text-[#4C4256]" />
                <h3 className="text-sm font-semibold text-[#4C4256]">POST /api/onboard JSON Payload Inspector</h3>
              </div>
              <button
                type="button"
                onClick={() => void copyToClipboard('json', payloadJson)}
                className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-1 text-xs font-medium text-[#4C4256] hover:bg-gray-50"
              >
                {copiedKey === 'json' ? <Check className="h-3.5 w-3.5 text-[#327864]" /> : <Copy className="h-3.5 w-3.5" />}
                {copiedKey === 'json' ? 'Copied!' : 'Copy JSON'}
              </button>
            </div>
            <pre className="max-h-72 overflow-auto whitespace-pre-wrap break-words bg-[#1e1e1e] px-4 py-3 font-mono text-[11px] leading-relaxed text-[#9cdcfe]">
              {payloadJson}
            </pre>
          </section>
        </aside>
      </div>

      {/* Live Confirmation Bar */}
      {confirmOpen && (
        <div className="flex shrink-0 flex-col gap-2 border-t-2 border-amber-400 bg-amber-50 px-6 py-3 sm:flex-row sm:items-center sm:justify-between">
          <div className="flex items-start gap-2">
            <ShieldAlert className="mt-0.5 h-5 w-5 shrink-0 text-amber-600" />
            <div>
              <p className="text-sm font-semibold text-amber-900">
                Confirm Live Onboarding for {payload.displayName} ({payload.email}) on Keith-DC01?
              </p>
              <p className="text-xs text-amber-800">
                POST /api/onboard · Tier: {payload.licenseBundle} · Target OU: {payload.targetOu} · Automated email to
                helpdesk@dynamicquest.com
              </p>
            </div>
          </div>
          <div className="flex items-center gap-2">
            <button
              type="button"
              onClick={() => setConfirmOpen(false)}
              className="rounded-md border border-amber-300 bg-white px-3 py-1.5 text-xs font-medium text-amber-900 hover:bg-amber-100"
            >
              Cancel
            </button>
            <button
              type="button"
              onClick={() => void executeOnboarding()}
              className="inline-flex items-center gap-1.5 rounded-md bg-amber-600 px-3 py-1.5 text-xs font-semibold text-white hover:bg-amber-700"
            >
              <Send className="h-3.5 w-3.5" /> Confirm &amp; Send to Keith-DC01
            </button>
          </div>
        </div>
      )}

      {/* Footer Submit Bar */}
      <footer className="flex shrink-0 flex-col gap-3 border-t border-gray-200 bg-gray-50 px-6 py-3 sm:flex-row sm:items-center sm:justify-between">
        <div className="min-w-0 text-xs">
          {banner ? (
            <span
              className={`inline-flex items-center gap-1.5 font-medium ${
                banner.tone === 'error' ? 'text-red-700' : banner.tone === 'success' ? 'text-[#327864]' : 'text-[#4C4256]'
              }`}
            >
              {banner.tone === 'error' ? <CircleX className="h-4 w-4 shrink-0" /> : <CircleCheck className="h-4 w-4 shrink-0" />}
              {banner.text}
            </span>
          ) : blockers.length === 0 ? (
            <span className="inline-flex items-center gap-1 font-medium text-[#327864]">
              <Check className="h-3.5 w-3.5" /> Ready to {executionMode === 'Scheduled' ? 'schedule' : 'execute'} onboarding for{' '}
              <strong>{displayName}</strong> ({effectiveEmail}).
            </span>
          ) : (
            <span className="inline-flex items-center gap-1 font-medium text-amber-700">
              <TriangleAlert className="h-3.5 w-3.5 shrink-0" /> {blockers[0]}
              {blockers.length > 1 && <span className="font-normal text-gray-500">(+{blockers.length - 1} more)</span>}
            </span>
          )}
        </div>

        <div className="flex shrink-0 items-center gap-2">
          <button
            type="button"
            disabled={blockers.length > 0 || submitting}
            onClick={() => {
              if (runMode === 'LiveWebhook') {
                setConfirmOpen(true);
              } else {
                void executeOnboarding();
              }
            }}
            data-testid="submit-onboarding"
            className="inline-flex items-center gap-1.5 rounded-md bg-[#327864] px-4 py-2 text-sm font-semibold text-white shadow-sm transition hover:bg-[#2a6654] disabled:cursor-not-allowed disabled:opacity-50"
          >
            {submitting ? (
              <>
                <LoaderCircle className="h-4 w-4 animate-spin" /> Provisioning on Keith-DC01…
              </>
            ) : executionMode === 'Scheduled' ? (
              <>
                <CalendarClock className="h-4 w-4" /> Schedule New Hire Onboarding
              </>
            ) : (
              <>
                <Play className="h-4 w-4" /> {runMode === 'LiveWebhook' ? 'Execute Onboarding on Keith-DC01' : 'Simulate Onboarding (Dry-Run)'}
              </>
            )}
          </button>
        </div>
      </footer>
    </div>
  );
}
