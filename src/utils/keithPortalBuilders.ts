/**
 * keithPortalBuilders.ts
 * ---------------------------------------------------------------------------
 * Pure utilities for the KEITH People & Access Portal:
 *  - Rule 1 / Rule 2 KEITH email alias generator + AD/M365 collision engine
 *  - No-MFA staging filter (excludes KB4Admin, Crew 01-24, rooms, vehicles, service accounts)
 *  - 48-hour urgent start-date detector
 *  - Dark-mode-safe KEITH HTML email builders (HR->IT Alert, DQ Onboarding, DQ Offboarding)
 *  - Microsoft Teams Adaptive Card v1.5 builders with @mentions for IT Admins
 * ---------------------------------------------------------------------------
 */

import type { EntraUser, ExecStep, OffboardPayload } from '../components/KeithOffboardModal';
import type { NoMfaStagingUser } from '../components/KeithOnboardPanel';
import {
  KEITH_DQ_EMAIL,
  KEITH_NO_MFA_GROUP_ID,
  KEITH_OFFBOARD_DQ_CC,
  KEITH_ONBOARD_IT_CC,
  KEITH_PALETTE,
  KEITH_PORTAL_CANONICAL_ORIGIN,
  MOBILE_DEVICE_TYPES,
  type AliasCollisionResult,
  type CalendarAttendeeEntry,
  type HrNewHireInput,
  type ItPart2Input,
  type MobileDeviceAsset,
  type MobileDeviceType,
  type PortalSubmissionRecord,
} from '../types/portal';

/* ========================================================================== */
/*  Sanitization & Formatting Helpers                                         */
/* ========================================================================== */

/** Formats internal license tier enum codes into clean human-readable labels. */
export function formatLicenseTierLabel(tier?: string | null): string {
  const raw = (tier ?? '').trim();
  if (!raw) return '—';
  switch (raw) {
    case 'StandardAndPhone':
      return 'Standard & Phone';
    case 'StandardOnly':
    case 'BusinessStandard':
      return 'Business Standard Only';
    case 'BasicOnly':
    case 'BusinessBasic':
      return 'Business Basic';
    default:
      return raw
        .replace(/([a-z0-9])([A-Z])/g, '$1 $2')
        .replace(/[_-]+/g, ' ')
        .replace(/\s+/g, ' ')
        .trim();
  }
}

export const DEFAULT_CALENDAR_REQUIRED_ATTENDEES: CalendarAttendeeEntry[] = [
  { email: 'IT@keithteam.com', name: 'KEITH IT', source: 'DefaultRequired' },
  { email: 'denglish@keithteam.com', name: 'Doyle English', source: 'DefaultRequired' },
  { email: 'amorales@keithteam.com', name: 'Alexis Morales', source: 'DefaultRequired' },
  { email: 'nconnors@keithteam.com', name: 'Nicole Connors', source: 'DefaultRequired' },
  { email: 'rmagee@keithteam.com', name: 'Rori Magee', source: 'DefaultRequired' },
  { email: 'jwerthaiser@keithteam.com', name: 'Julia Werthaiser', source: 'DefaultRequired' },
  { email: 'ldintelman@keithteam.com', name: 'Liza Dintelman', source: 'DefaultRequired' },
];

export const DEFAULT_CALENDAR_OPTIONAL_LEADERS: CalendarAttendeeEntry[] = [
  { email: 'alazowick@keithteam.com', name: 'Alex Lazowick', title: 'Leadership', source: 'Baseline' },
  { email: 'bmerritt@keithteam.com', name: 'Bryan Merritt', title: 'Leadership', source: 'Baseline' },
  { email: 'DKeith@keithteam.com', name: 'Dodie Keith-Lazowick', title: 'Leadership', source: 'Baseline' },
  { email: 'Elizabeth@KEITHteam.com', name: 'Elizabeth Underwood', title: 'Leadership', source: 'Baseline' },
  { email: 'gchavarria@keithteam.com', name: 'Greg Chavarria', title: 'Leadership', source: 'Baseline' },
  { email: 'ltreviranus@keithteam.com', name: 'Lori Treviranus', title: 'Leadership', source: 'Baseline' },
  { email: 'mmeyers@keithteam.com', name: 'Michael H. Meyers', title: 'Leadership', source: 'Baseline' },
  { email: 'MVonderMeulen@keithteam.com', name: 'Michael Vonder Meulen', title: 'Leadership', source: 'Baseline' },
  { email: 'pweinberg@keithteam.com', name: 'Paul Weinberg', title: 'Leadership', source: 'Baseline' },
  { email: 'vherrera@keithteam.com', name: 'Victor H. Herrera', title: 'Leadership', source: 'Baseline' },
];

export function formatEmploymentTypeCalendarTag(employmentType?: string): string {
  const val = (employmentType ?? '').trim();
  if (/intern.*full/i.test(val) || /^full[- ]?time$/i.test(val)) return 'FULL TIME';
  if (/^part[- ]?time$/i.test(val)) return 'PART TIME';
  if (/^intern$/i.test(val)) return 'INTERN';
  if (/^contractor$/i.test(val)) return 'CONTRACTOR';
  return (val || 'FULL TIME').replace(/-/g, ' ').toUpperCase();
}

export function buildDefaultFirstDaySubject(
  fullName: string,
  employmentType?: string,
  jobTitle?: string,
): string {
  const name = fullName.trim() || 'New Hire';
  const tag = formatEmploymentTypeCalendarTag(employmentType);
  const title = (jobTitle ?? '').trim();
  return title ? `${name} 1st day (${tag}) - ${title}` : `${name} 1st day (${tag})`;
}

export function buildDefaultFirstDayNotes(
  orientationMode?: string,
  transitionNotes?: string,
): string {
  const lines: string[] = [];
  const tNote = (transitionNotes ?? '').trim();
  if (tNote) lines.push(tNote);
  const modeWord = /virtual/i.test(orientationMode ?? '') ? 'virtual' : 'in-person';
  lines.push(`Will attend ${modeWord} HR Orientation`);
  return lines.join('\n');
}

export const PROTECTED_KEITH_OFFICE_PHONES = new Set<string>([
  '9544432847',
  '9547511838',
  '9547883400',
  '3056675474',
  '7724053959',
  '5614690992',
]);

export function normalizeUsPhone10(phone?: string | null): string {
  const digits = (phone ?? '').replace(/\D/g, '');
  if (digits.length === 11 && digits.startsWith('1')) return digits.slice(1);
  if (digits.length === 10) return digits;
  return '';
}

export function formatUsPhone10(digits10: string): string {
  if (digits10.length !== 10) return digits10;
  return `(${digits10.slice(0, 3)}) ${digits10.slice(3, 6)}-${digits10.slice(6)}`;
}

export function isProtectedKeithOfficePhone(phone?: string | null): boolean {
  const d10 = normalizeUsPhone10(phone);
  return Boolean(d10 && PROTECTED_KEITH_OFFICE_PHONES.has(d10));
}

export function escapeHtml(s: string): string {
  return (s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

/** Strips spaces, apostrophes, hyphens, and non-alphanumeric characters for AD/Email aliases. */
export const sanitizeAliasToken = (s: string) => (s ?? '').replace(/[^a-zA-Z0-9]/g, '').toLowerCase();

export function buildDisplayNameFromHr(hr: Pick<HrNewHireInput, 'firstName' | 'middleName' | 'lastName'>): string {
  return [hr.firstName.trim(), hr.middleName.trim(), hr.lastName.trim()].filter(Boolean).join(' ');
}

export function formatCertificationLine(hr: Pick<HrNewHireInput, 'certifications' | 'certificationCustomText'>): string {
  const custom = hr.certificationCustomText
    .split(/[,\s]+/)
    .map((x) => x.trim().toUpperCase())
    .filter(Boolean);
  const all = [...new Set([...hr.certifications.map((c) => c.trim().toUpperCase()), ...custom])];
  return all.join(', ');
}

export function resolveEffectiveLocation(hr: Pick<HrNewHireInput, 'location' | 'locationOtherText' | 'remoteLocation' | 'remoteLocationOtherText'>): string {
  const base = hr.location === 'Other' ? hr.locationOtherText.trim() || 'Other' : hr.location;
  if ((hr.location === 'Remote' || hr.location === 'Other') && hr.remoteLocation) {
    const sub = hr.remoteLocation === 'Other' ? hr.remoteLocationOtherText.trim() || 'Other' : hr.remoteLocation;
    return `${base} (${sub})`;
  }
  return base;
}

export function computeSuggestedHrGroups(location: string, department: string): string[] {
  const set = new Set<string>();
  const locMap: Record<string, string> = {
    Miami: 'Miami Office',
    'Corporate Office': 'Corporate Office',
    Remote: 'Corporate Office Remote',
    'West Palm': 'West Palm Office',
    'Port Saint Lucie': 'Port Saint Lucie',
    Orlando: 'Orlando Office',
  };
  if (locMap[location]) set.add(locMap[location]);

  const deptMap: Record<string, string[]> = {
    CEI: ['Field-Inspectors', 'Engineering'],
    Civil: ['Engineering'],
    Corporate: ['Administration'],
    Finance: ['Accounting'],
    HR: ['Human Resources'],
    IT: ['Administration'],
    Landscape: ['Landscape Architecture'],
    'Marketing FDOT': ['Marketing'],
    'Marketing P2': ['Marketing'],
    Operations: ['Administration'],
    Planning: ['Planning'],
    SUE: ['SUE'],
    Survey: ['Survey'],
    Transportation: ['Transportation'],
    'Utility Coordination': ['Utility Coordination'],
  };
  for (const g of deptMap[department] ?? []) set.add(g);
  return [...set];
}

export function isStartingWithin48Hours(startDate: string, nowMs = Date.now()): boolean {
  if (!startDate) return false;
  const parsed = new Date(`${startDate}T09:00:00`);
  if (Number.isNaN(parsed.getTime())) return false;
  const diffHours = (parsed.getTime() - nowMs) / (1000 * 60 * 60);
  return diffHours <= 48 && diffHours >= -72;
}

/* ========================================================================== */
/*  Alias Generation & Live Collision Fallback Engine                         */
/* ========================================================================== */

/** Rule 1 (Primary): firstinitial + lastname (e.g. John Doe -> jdoe) */
export function buildPrimaryAlias(firstName: string, lastName: string): string {
  const f = sanitizeAliasToken(firstName);
  const l = sanitizeAliasToken(lastName);
  if (!f && !l) return '';
  if (!l) return f;
  return `${f.slice(0, 1)}${l}`;
}

/** Rule 2 (Fallback): firstname + lastinitial (e.g. John Doe -> johnd) */
export function buildFallbackAlias(firstName: string, lastName: string): string {
  const f = sanitizeAliasToken(firstName);
  const l = sanitizeAliasToken(lastName);
  if (!f && !l) return '';
  if (!l) return f;
  return `${f}${l.slice(0, 1)}`;
}

interface RawAliasCheck {
  ok?: boolean;
  alias?: string;
  assignedAlias?: string;
  email?: string;
  primaryAlias?: string;
  primaryEmail?: string;
  primaryAvailable?: boolean;
  isPrimaryAvailable?: boolean;
  assignedEmail?: string;
  ruleUsed?: string;
  conflictSource?: string;
  explanation?: string;
  statusMessage?: string;
  existsInAD?: boolean;
  existsInM365?: boolean;
  available?: boolean;
  collisionDetected?: boolean;
  collisionObject?: string;
  collidingDisplayName?: string;
  collisionSource?: string;
  collisionReason?: string;
  fallbackAlias?: string;
  fallbackEmail?: string;
  fallbackAvailable?: boolean;
  effectiveAlias?: string;
  effectiveEmail?: string;
}

async function queryAliasCheckApi(params: {
  firstName: string;
  middleName?: string;
  lastName: string;
  excludeHandoffId?: string;
}): Promise<RawAliasCheck | null> {
  // Primary: POST /api/check-alias
  try {
    const res = await fetch('/api/check-alias', {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Accept: 'application/json',
      },
      cache: 'no-store',
      body: JSON.stringify({
        firstName: params.firstName,
        middleName: params.middleName ?? '',
        lastName: params.lastName,
        excludeHandoffId: params.excludeHandoffId ?? '',
      }),
      signal: AbortSignal.timeout(7_000),
    });
    if (res.ok) {
      const ct = res.headers.get('content-type') ?? '';
      const text = await res.text();
      if (!/text\/html/i.test(ct) && !/^\s*<!doctype html/i.test(text)) {
        return JSON.parse(text) as RawAliasCheck;
      }
    }
  } catch {
    /* fallback to GET below */
  }

  // Secondary: GET /api/check-alias?firstName=...&middleName=...&lastName=...
  const qs = new URLSearchParams({
    firstName: params.firstName,
    lastName: params.lastName,
  });
  if (params.middleName?.trim()) qs.set('middleName', params.middleName.trim());
  if (params.excludeHandoffId?.trim()) qs.set('excludeHandoffId', params.excludeHandoffId.trim());

  const urls = [
    `/api/check-alias?${qs.toString()}`,
    `/api/validate-alias?${qs.toString()}`,
  ];
  for (const url of urls) {
    try {
      const res = await fetch(url, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        cache: 'no-store',
        signal: AbortSignal.timeout(7_000),
      });
      if (!res.ok) continue;
      const ct = res.headers.get('content-type') ?? '';
      const text = await res.text();
      if (/text\/html/i.test(ct) || /^\s*<!doctype html/i.test(text)) continue;
      return JSON.parse(text) as RawAliasCheck;
    } catch {
      /* try next endpoint */
    }
  }
  return null;
}

function findInLocalDirectory(alias: string, directory: EntraUser[]): EntraUser | undefined {
  const clean = (alias ?? '').replace(/[^a-zA-Z0-9.]/g, '').replace(/^\.+|\.+$/g, '').toLowerCase();
  const email = `${clean}@keithteam.com`;
  return directory.find((u) => {
    const uAlias = (u.alias ?? '').replace(/[^a-zA-Z0-9.]/g, '').toLowerCase();
    return uAlias === clean || u.mail.trim().toLowerCase() === email;
  });
}

/**
 * Resolves the enforced KEITH email alias using POST/GET /api/check-alias
 * (with full local directory fallback if offline):
 *   1. firstInitial + lastName (firstInitialLastName)
 *   2. firstName + lastInitial (firstNameLastInitial)
 *   3. firstInitial + middleInitial + lastName (firstMiddleInitialLastName)
 *   4. firstName.lastName (firstDotLast)
 *   5. numeric suffix (numericSuffix)
 */
export async function resolveAliasWithCollision(
  firstName: string,
  lastName: string,
  directory: EntraUser[],
  opts?: { middleName?: string; excludeHandoffId?: string },
): Promise<AliasCollisionResult> {
  const f = sanitizeAliasToken(firstName);
  const m = sanitizeAliasToken(opts?.middleName ?? '');
  const l = sanitizeAliasToken(lastName);
  const primaryAlias = buildPrimaryAlias(firstName, lastName);
  const fallbackAlias = buildFallbackAlias(firstName, lastName);
  const primaryEmail = primaryAlias ? `${primaryAlias}@keithteam.com` : '';
  const fallbackEmail = fallbackAlias ? `${fallbackAlias}@keithteam.com` : '';

  if (!primaryAlias || !f || !l) {
    return {
      primaryAlias: '',
      primaryEmail: '',
      isPrimaryAvailable: false,
      fallbackAlias: '',
      fallbackEmail: '',
      effectiveAlias: '',
      effectiveEmail: '',
      collisionDetected: false,
      available: false,
      source: 'directory-fallback',
    };
  }

  // Try live backend POST /api/check-alias first
  const remote = await queryAliasCheckApi({
    firstName,
    middleName: opts?.middleName,
    lastName,
    excludeHandoffId: opts?.excludeHandoffId,
  });

  if (remote && (remote.assignedEmail || remote.effectiveEmail || remote.primaryEmail)) {
    const rPrimaryEmail = (remote.primaryEmail || primaryEmail).toLowerCase();
    const rPrimaryAlias = (remote.primaryAlias || rPrimaryEmail.split('@')[0] || primaryAlias).toLowerCase();
    const rAssignedEmail = (remote.assignedEmail || remote.effectiveEmail || remote.email || primaryEmail).toLowerCase();
    const rAssignedAlias = (remote.assignedAlias || remote.effectiveAlias || remote.alias || rAssignedEmail.split('@')[0]).toLowerCase();
    const isPrimaryAvail =
      typeof remote.isPrimaryAvailable === 'boolean'
        ? remote.isPrimaryAvailable
        : typeof remote.primaryAvailable === 'boolean'
          ? remote.primaryAvailable
          : remote.collisionDetected === false;
    const ruleUsed = remote.ruleUsed || (isPrimaryAvail ? 'firstInitialLastName' : 'firstNameLastInitial');
    const conflictSource = remote.conflictSource || remote.collisionSource || (isPrimaryAvail ? '' : 'Active Directory');
    const explanation =
      remote.explanation ||
      (isPrimaryAvail
        ? `Available — ${rPrimaryEmail} is open.`
        : `Assigned ${rAssignedEmail} (first name + last initial) because ${rPrimaryEmail} is already taken.`);
    const statusMessage =
      remote.statusMessage ||
      (isPrimaryAvail
        ? `Available — ${rPrimaryEmail} is open.`
        : `${rPrimaryEmail} is already taken — assigned ${rAssignedEmail} (firstname + last initial)`);

    // Also double-check against local directory in case AD/Graph was offline in dev mode
    const dirHitPrimary = findInLocalDirectory(rPrimaryAlias, directory);
    if (isPrimaryAvail && !dirHitPrimary) {
      return {
        primaryAlias: rPrimaryAlias,
        primaryEmail: rPrimaryEmail,
        isPrimaryAvailable: true,
        fallbackAlias,
        fallbackEmail,
        effectiveAlias: rAssignedAlias,
        effectiveEmail: rAssignedEmail,
        ruleUsed,
        explanation,
        statusMessage,
        collisionDetected: false,
        available: true,
        source: 'live',
      };
    }
    if (!isPrimaryAvail) {
      return {
        primaryAlias: rPrimaryAlias,
        primaryEmail: rPrimaryEmail,
        isPrimaryAvailable: false,
        fallbackAlias,
        fallbackEmail,
        effectiveAlias: rAssignedAlias,
        effectiveEmail: rAssignedEmail,
        ruleUsed,
        explanation,
        statusMessage,
        collisionDetected: true,
        collisionReason: remote.collisionReason || explanation,
        collisionSource: conflictSource,
        available: remote.available !== false,
        source: 'live',
      };
    }
  }

  // Local directory fallback (e.g. offline preview / Vite dev without DC01)
  const candidates: { alias: string; rule: string; label: string }[] = [];
  const seen = new Set<string>();
  const addCand = (alias: string, rule: string, label: string) => {
    const clean = alias.replace(/[^a-zA-Z0-9.]/g, '').replace(/^\.+|\.+$/g, '').toLowerCase();
    if (clean && !seen.has(clean)) {
      seen.add(clean);
      candidates.push({ alias: clean, rule, label });
    }
  };
  addCand(primaryAlias, 'firstInitialLastName', 'first initial + last name');
  addCand(fallbackAlias, 'firstNameLastInitial', 'first name + last initial');
  if (m) addCand(`${f.slice(0, 1)}${m.slice(0, 1)}${l}`, 'firstMiddleInitialLastName', 'first initial + middle initial + last name');
  addCand(`${f}.${l}`, 'firstDotLast', 'first name . last name');
  for (let n = 2; n <= 12; n += 1) {
    addCand(`${primaryAlias}${n}`, 'numericSuffix', `numeric suffix (${n})`);
  }

  const dirHit1 = findInLocalDirectory(primaryAlias, directory);
  if (!dirHit1) {
    return {
      primaryAlias,
      primaryEmail,
      isPrimaryAvailable: true,
      fallbackAlias,
      fallbackEmail,
      effectiveAlias: primaryAlias,
      effectiveEmail: primaryEmail,
      ruleUsed: 'firstInitialLastName',
      explanation: `Available — ${primaryEmail} is open.`,
      statusMessage: `Available — ${primaryEmail} is open.`,
      collisionDetected: false,
      available: true,
      source: 'directory-fallback',
    };
  }

  const chosen = candidates.slice(1).find((c) => !findInLocalDirectory(c.alias, directory)) ?? candidates[1];
  const chosenEmail = `${chosen.alias}@keithteam.com`;
  const chosenAvail = !findInLocalDirectory(chosen.alias, directory);
  const explanation =
    chosen.rule === 'firstNameLastInitial'
      ? `Assigned ${chosenEmail} (first name + last initial) because ${primaryEmail} is already taken.`
      : `Assigned ${chosenEmail} (${chosen.label}) because ${primaryEmail} is already taken.`;
  const statusMessage =
    chosen.rule === 'firstNameLastInitial'
      ? `${primaryEmail} is already taken — assigned ${chosenEmail} (firstname + last initial)`
      : `${primaryEmail} is already taken — assigned ${chosenEmail} (${chosen.label})`;

  return {
    primaryAlias,
    primaryEmail,
    isPrimaryAvailable: false,
    fallbackAlias,
    fallbackEmail,
    effectiveAlias: chosen.alias,
    effectiveEmail: chosenEmail,
    ruleUsed: chosen.rule,
    explanation,
    statusMessage,
    collisionDetected: true,
    collisionReason: `Rule 1 (${primaryEmail}) collided with ${dirHit1.displayName} (${dirHit1.mail}) — assigned ${chosenEmail}.`,
    collisionSource: 'Active Directory',
    available: chosenAvail,
    source: 'directory-fallback',
  };
}

/* ========================================================================== */
/*  No-MFA Staging User Guardrail Filter                                      */
/* ========================================================================== */

export const PROTECTED_NO_MFA_OBJECT_IDS = new Set<string>([
  'c8ac0ee3-c398-4166-bfbe-2eee576b6c7a', // KnowBe4 Admin
]);

export const PROTECTED_NO_MFA_ALIASES = new Set<string>([
  'kb4admin',
  'knowbe4admin',
  'constructionservices',
  'crew01', 'crew02', 'crew03', 'crew04', 'crew05', 'crew06',
  'crew07', 'crew08', 'crew09', 'crew10', 'crew11', 'crew12',
  'crew13', 'crew14', 'crew15', 'crew16', 'crew17', 'crew18',
  'crew19', 'crew20', 'crew21', 'crew22', 'crew23', 'crew24',
  'dq.admin',
  'keithdrones',
  'keithfrontdeskpompano',
  'inspector1', 'inspector2', 'inspector3', 'inspector4', 'inspector5', 'inspector6',
  'it',
  'marketing',
  'confmiamibeacha',
  'orlandoconf',
  'breakrooma',
  'breakroomb',
  'confpompanobeacha',
  'confpompanobeachb',
  'confpompanobeachc',
  'proposals',
  'keithscans',
  'wpbconf',
  'laipad',
  'pcreports',
  'peeralerts',
  'pompanobackroom',
  'surveytrimble',
  'keithengage',
  'alexoffice',
]);

const EXCLUDED_NO_MFA_DISPLAY_RE =
  /^(?:crew\s*\d+|service|svc[-_]|conf(?:erence)?\s*room|board\s*room|training\s*room|wellness\s*room|vehicle|truck|fleet|kna\s*admin|knowbe4\b|kb4admin|landscape\s*general|sue\s*guest)/i;

export function isExcludedNoMfaAccount(
  user: Pick<NoMfaStagingUser, 'id' | 'displayName' | 'email' | 'alias'>,
): boolean {
  const id = (user.id ?? '').trim().toLowerCase();
  if (id && PROTECTED_NO_MFA_OBJECT_IDS.has(id)) return true;

  const email = (user.email ?? '').trim().toLowerCase();
  const emailAlias = email ? email.split('@')[0].trim().toLowerCase() : '';
  const alias = (user.alias ?? '').trim().toLowerCase();
  const displayName = (user.displayName ?? '').trim();

  // Exact alias equality (never substring match short aliases like 'it' or 'marketing')
  for (const cand of [emailAlias, alias]) {
    if (!cand) continue;
    if (PROTECTED_NO_MFA_ALIASES.has(cand)) return true;
    if (/^(?:crew|inspector)\d+$/.test(cand)) return true;
    if (/^(?:svc[_-]|service[_-]|room[_-]|conf[_-]|truck\d+|vehicle\d+|noreply|scanner|copier)/.test(cand)) {
      return true;
    }
  }

  if (/^knowbe4\b|knowbe4|\bkb4\b/i.test(displayName)) return true;
  if (EXCLUDED_NO_MFA_DISPLAY_RE.test(displayName)) return true;
  if (/\b(?:conference\s*room|board\s*room|huddle\s*room|conf[\s_-]+rm|vehicle|crew\s*\d{1,2})\b/i.test(displayName)) {
    return true;
  }
  return false;
}

export function filterNoMfaStagingUsers(users: NoMfaStagingUser[]): NoMfaStagingUser[] {
  return users.filter((u) => {
    if (u.accountEnabled === false || u.enabled === false) return false;
    return !isExcludedNoMfaAccount(u);
  });
}

/* ========================================================================== */
/*  Dark-Mode-Safe KEITH Branded HTML Email Builders                          */
/* ========================================================================== */

function formatListOrNone(items: string[]): string {
  return items.length > 0 ? items.map((x) => escapeHtml(x)).join(', ') : '<span style="color:#6b7280;">None</span>';
}

function formatOfficeKeysLine(hr: HrNewHireInput): string {
  const keys = hr.officeKeys.filter(Boolean);
  if (hr.officeKeysOtherText.trim()) keys.push(hr.officeKeysOtherText.trim());
  return keys.length > 0 ? keys.join(', ') : 'No Key';
}

function formatHardwareLine(choice: string, otherText: string): string {
  return choice === 'Other' && otherText.trim() ? `Other (${otherText.trim()})` : choice;
}

function formatOtherEquipmentLine(hr: HrNewHireInput): string {
  const items = [...hr.otherEquipment];
  if (hr.otherEquipmentText.trim()) items.push(hr.otherEquipmentText.trim());
  return items.length > 0 ? items.join(', ') : 'Not Applicable';
}

/**
 * Returns HR-requested mobile/cellular hardware items excluding "Not Applicable".
 * Preserves existing hrData.otherEquipment + hrData.otherEquipmentText schema.
 */
export function getRequestedMobileEquipment(
  hr?: Pick<HrNewHireInput, 'otherEquipment' | 'otherEquipmentText'> | null,
): string[] {
  if (!hr || !Array.isArray(hr.otherEquipment)) return [];
  const otherDetail = (hr.otherEquipmentText ?? '').trim();
  const out: string[] = [];
  for (const raw of hr.otherEquipment) {
    const item = String(raw ?? '').trim();
    if (!item || item.toLowerCase() === 'not applicable') continue;
    if (item === 'Other' && otherDetail) {
      out.push(`Other (${otherDetail})`);
    } else {
      out.push(item);
    }
  }
  return out;
}

/** Returns true when HR requested Outlook, Teams & Deltek installed on a personal phone. */
export function isPersonalPhoneAppsRequested(
  hr?: Pick<HrNewHireInput, 'installMobileApps'> | null,
  recordFlag?: 'Yes' | 'No',
): boolean {
  return (recordFlag ?? hr?.installMobileApps) === 'Yes';
}

/** Seeds one editable IT mobile asset row per HR-selected cellular/mobile equipment type. */
export function seedMobileDevicesFromHr(
  hr?: Pick<HrNewHireInput, 'otherEquipment' | 'otherEquipmentText'> | null,
): MobileDeviceAsset[] {
  if (!hr || !Array.isArray(hr.otherEquipment)) return [];
  const allowed = new Set<string>(MOBILE_DEVICE_TYPES);
  const seeded: MobileDeviceAsset[] = [];
  let idx = 0;
  for (const raw of hr.otherEquipment) {
    const item = String(raw ?? '').trim();
    if (!item || item.toLowerCase() === 'not applicable') continue;
    const deviceType: MobileDeviceType = allowed.has(item) ? (item as MobileDeviceType) : 'Other';
    seeded.push({
      id: `seed-${idx++}-${deviceType.toLowerCase().replace(/\s+/g, '-')}`,
      deviceType,
      phoneNumber: '',
      simNumber: '',
      imei: '',
      manufacturer: '',
      model: deviceType === 'Other' && hr.otherEquipmentText?.trim() ? hr.otherEquipmentText.trim() : '',
    });
  }
  return seeded;
}

/** Sanitizes mobile device inventory rows before persistence or email rendering. */
export function sanitizeMobileDevices(devices?: MobileDeviceAsset[] | null): MobileDeviceAsset[] {
  if (!Array.isArray(devices)) return [];
  const allowed = new Set<string>(MOBILE_DEVICE_TYPES);
  return devices.map((d) => ({
    deviceType: allowed.has(d.deviceType) ? d.deviceType : 'Other',
    phoneNumber: (d.phoneNumber ?? '').trim(),
    simNumber: (d.simNumber ?? '').trim(),
    imei: (d.imei ?? '').trim(),
    manufacturer: (d.manufacturer ?? '').trim(),
    model: (d.model ?? '').trim(),
  }));
}

/**
 * Alert email sent from IT@keithteam.com to IT@keithteam.com immediately
 * when HR submits Part 1, with a deep link to Complete IT Setup (Part 2).
 */
export function buildHrToItAlertEmailHtml(
  submission: PortalSubmissionRecord,
  _portalOrigin: string = KEITH_PORTAL_CANONICAL_ORIGIN,
): string {
  const hr = submission.hrData;
  const part2Url = `${KEITH_PORTAL_CANONICAL_ORIGIN}/?tab=it-queue&handoffId=${encodeURIComponent(submission.handoffId)}`;
  const urgent = hr ? isStartingWithin48Hours(hr.startDate) : false;
  const shipNeeded = hr && (hr.provideComputer !== 'No' || hr.provideRemoteWorkstation !== 'No') && hr.shippingAddress.trim();

  return `
<div style="background-color:#f4f3f6;padding:16px;font-family:'Segoe UI',Arial,sans-serif;">
  <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="max-width:720px;margin:0 auto;background-color:#ffffff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr>
      <td style="background-color:${KEITH_PALETTE.primaryGrey};padding:18px 22px;border-bottom:4px solid ${KEITH_PALETTE.primaryGreen};">
        <div style="font-size:18px;font-weight:700;color:#ffffff;margin:0;">KEITH People &amp; Access Portal — New Hire IT Handoff</div>
        <div style="font-size:12.5px;font-weight:600;color:${KEITH_PALETTE.turquoise};margin-top:4px;">
          Submitted by ${escapeHtml(submission.submittedByName)} (${escapeHtml(submission.submittedByEmail)}) · Action Required by IT
        </div>
      </td>
    </tr>
    <tr>
      <td style="padding:20px 22px;background-color:#ffffff;color:#1f1b24;font-size:13.5px;line-height:1.5;">
        ${
          urgent
            ? `<div style="margin-bottom:14px;padding:10px 14px;background-color:#fff5f3;border-left:6px solid ${KEITH_PALETTE.coral};color:#7f1d1d;font-weight:600;">
                URGENT START DATE ALERT: ${escapeHtml(submission.employeeName)} starts on ${escapeHtml(hr?.startDate ?? '')} (within 48 hours).
               </div>`
            : ''
        }
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;font-size:13px;margin-bottom:16px;">
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;width:190px;">New Hire Name</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;"><strong>${escapeHtml(submission.employeeName)}</strong></td>
          </tr>
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Title &amp; Certs</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(submission.title)}${hr && formatCertificationLine(hr) ? ` (${escapeHtml(formatCertificationLine(hr))})` : ''}</td>
          </tr>
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Start Date</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;"><strong>${escapeHtml(hr?.startDate ?? 'TBD')}</strong></td>
          </tr>
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Dept &amp; Location</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(submission.department)} · ${escapeHtml(submission.location)}</td>
          </tr>
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Supervisor</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(hr?.supervisorIsOther ? hr.supervisorOtherText : hr?.supervisorName || '—')}</td>
          </tr>
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Hardware &amp; Access</td>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">
              Computer: <strong>${escapeHtml(hr ? formatHardwareLine(hr.provideComputer, hr.provideComputerOtherText) : '—')}</strong> ·
              Remote Workstation: <strong>${escapeHtml(hr ? formatHardwareLine(hr.provideRemoteWorkstation, hr.provideRemoteWorkstationOtherText) : '—')}</strong> ·
              Other: ${escapeHtml(hr ? formatOtherEquipmentLine(hr) : 'Not Applicable')} ·
              Fob: <strong>${escapeHtml(hr?.officeFob ?? 'N/A')}</strong> ·
              Keys: ${escapeHtml(hr ? formatOfficeKeysLine(hr) : 'No Key')}
            </td>
          </tr>
          ${
            shipNeeded
              ? `<tr>
                  <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f0f5f8;color:${KEITH_PALETTE.blue};font-weight:700;">Shipping Address</td>
                  <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(hr!.shippingAddress)}</td>
                 </tr>`
              : ''
          }
          ${
            hr?.notes.trim()
              ? `<tr>
                  <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">HR Notes</td>
                  <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(hr.notes)}</td>
                 </tr>`
              : ''
          }
        </table>
        <div style="text-align:left;margin-top:18px;">
          <a href="${part2Url}" style="display:inline-block;background-color:${KEITH_PALETTE.primaryGreen};color:#ffffff;text-decoration:none;font-weight:700;font-size:14px;padding:11px 20px;border-radius:6px;">
            Complete IT Setup (Part 2) &rarr;
          </a>
        </div>
      </td>
    </tr>
  </table>
</div>`.trim();
}

/**
 * Microsoft Teams Adaptive Card v1.4 + HTML Body (text) payload posted via
 * Power Platform webhook to "IT Onboarding and Offboarding" with IT Admin @mentions.
 */
export function buildTeamsAdaptiveCardPayload(
  submission: PortalSubmissionRecord,
  _portalOrigin: string = KEITH_PORTAL_CANONICAL_ORIGIN,
  eventType: 'hr-handoff' | 'it-completed',
  executedByName?: string,
) {
  const part2Url = `${KEITH_PORTAL_CANONICAL_ORIGIN}/?tab=it-queue&handoffId=${encodeURIComponent(submission.handoffId)}`;
  const historyUrl = `${KEITH_PORTAL_CANONICAL_ORIGIN}/?tab=it-history`;
  const hr = submission.hrData;

  if (eventType === 'it-completed') {
    const execName = executedByName || submission.executedByName || 'IT Admin';
    const summaryText = [
      `<p><strong>KEITH Onboarding Completed by ${escapeHtml(execName)}</strong></p>`,
      `<p><strong>New Hire Name:</strong> ${escapeHtml(submission.employeeName)}<br/>`,
      `<strong>Assigned Email:</strong> ${escapeHtml(submission.assignedEmail)}<br/>`,
      `<strong>Title &amp; Dept:</strong> ${escapeHtml(submission.title)} &middot; ${escapeHtml(submission.department)} (${escapeHtml(submission.location)})<br/>`,
      `<strong>Start Date:</strong> ${escapeHtml(hr?.startDate || submission.startDate || 'Immediate')}<br/>`,
      `<a href="${historyUrl}">Open IT Ledger &rarr;</a></p>`,
    ].join('');

    return {
      type: 'message',
      text: summaryText,
      attachments: [
        {
          contentType: 'application/vnd.microsoft.card.adaptive',
          contentUrl: null,
          content: {
            $schema: 'http://adaptivecards.io/schemas/adaptive-card.json',
            type: 'AdaptiveCard',
            version: '1.4',
            body: [
              {
                type: 'TextBlock',
                text: `Completed by ${execName}`,
                weight: 'Bolder',
                size: 'Medium',
                color: 'Good',
              },
              {
                type: 'FactSet',
                facts: [
                  { title: 'New Hire', value: submission.employeeName },
                  { title: 'Assigned Email', value: submission.assignedEmail },
                  { title: 'Department / Office', value: `${submission.department} · ${submission.location}` },
                  { title: 'Start Date', value: hr?.startDate || submission.startDate || 'Immediate' },
                ],
              },
            ],
            actions: [
              {
                type: 'Action.OpenUrl',
                title: 'View IT Ledger',
                url: historyUrl,
              },
            ],
          },
        },
      ],
    };
  }

  const startDateDisplay = hr?.startDate || submission.startDate || 'TBD';
  const handoffText = [
    `<p><strong>New Hire Onboarding Handoff: ${escapeHtml(submission.employeeName)}</strong></p>`,
    `<p><strong>Title:</strong> ${escapeHtml(submission.title)}<br/>`,
    `<strong>Department:</strong> ${escapeHtml(submission.department)} (${escapeHtml(submission.location)})<br/>`,
    `<strong>Start Date:</strong> ${escapeHtml(startDateDisplay)}<br/>`,
    `<strong>HR Submitter:</strong> ${escapeHtml(submission.submittedByName)} (${escapeHtml(submission.submittedByEmail)})<br/>`,
    `<a href="${part2Url}">Complete IT Setup (Part 2) &rarr;</a></p>`,
  ].join('');

  return {
    type: 'message',
    text: handoffText,
    attachments: [
      {
        contentType: 'application/vnd.microsoft.card.adaptive',
        contentUrl: null,
        content: {
          $schema: 'http://adaptivecards.io/schemas/adaptive-card.json',
          type: 'AdaptiveCard',
          version: '1.4',
          body: [
            {
              type: 'TextBlock',
              text: `New Hire Onboarding Handoff: ${submission.employeeName}`,
              weight: 'Bolder',
              size: 'Medium',
              wrap: true,
            },
            {
              type: 'TextBlock',
              text: '<at>Doyle English</at> <at>Alexis Morales</at> <at>D\'Angelo Brown</at> — HR submitted a new hire request ready for Part 2 IT Setup.',
              wrap: true,
            },
            {
              type: 'FactSet',
              facts: [
                { title: 'Role', value: `${submission.title} (${submission.department})` },
                { title: 'Location', value: submission.location },
                { title: 'Start Date', value: startDateDisplay },
                { title: 'Submitted By', value: `${submission.submittedByName} (${submission.submittedByEmail})` },
                { title: 'Handoff ID', value: submission.handoffId },
              ],
            },
          ],
          actions: [
            {
              type: 'Action.OpenUrl',
              title: 'Complete IT Setup (Part 2) ->',
              url: part2Url,
            },
          ],
          msteams: {
            entities: [
              {
                type: 'mention',
                text: '<at>Doyle English</at>',
                mentioned: { id: 'denglish@keithteam.com', name: 'Doyle English' },
              },
              {
                type: 'mention',
                text: '<at>Alexis Morales</at>',
                mentioned: { id: 'amorales@keithteam.com', name: 'Alexis Morales' },
              },
              {
                type: 'mention',
                text: "<at>D'Angelo Brown</at>",
                mentioned: { id: 'dbrown@keithteam.com', name: "D'Angelo Brown" },
              },
            ],
          },
        },
      },
    ],
  };
}

/**
 * Builds the dark-mode-safe KEITH branded HTML email for Dynamic Quest Onboarding.
 * Follows Section E styling strictly:
 *   - Header & Top Summary Table in Primary Grey (#4C4256) with #A0DDCF Turquoise subtitle
 *   - Section 1 (Action Required by DQ) with 6px solid #FC8473 Coral left border
 *   - Section 2 (Completed by KEITH IT) with 6px solid #327864 Primary Green left border
 * Never CC HR on onboarding completion emails.
 */
export function buildDqOnboardingEmailHtml(
  hr: HrNewHireInput,
  it: ItPart2Input,
  submittedByName: string,
  executedByName: string,
): string {
  const fullName = buildDisplayNameFromHr(hr) || '(New Hire)';
  const certs = formatCertificationLine(hr);
  const locationText = resolveEffectiveLocation(hr);
  const needsDqLicense = it.licenseOutOfStock || it.forceDqLicensePurchase;
  const isNoComputer = hr.provideComputer === 'No';
  const isCloudOnly = isNoComputer || it.licenseBundle === 'BusinessBasic';
  const effectiveExcludeKb4 = isNoComputer || hr.excludeFromKnowBe4;
  const bundleLabel =
    it.licenseBundle === 'StandardAndPhone'
      ? 'Microsoft 365 Business Standard + Microsoft Teams Phone Standard'
      : it.licenseBundle === 'BusinessStandard'
        ? 'Microsoft 365 Business Standard'
        : 'Microsoft 365 Business Basic (Cloud-Only)';

  const m365Final = [
    ...(it.includeAllSiteStaff ? ['All Site Staff'] : []),
    ...hr.m365Groups,
    ...(hr.m365GroupOtherText.trim() ? [hr.m365GroupOtherText.trim()] : []),
  ].filter((v, i, a) => v && a.indexOf(v) === i);

  const shippingNote =
    (hr.provideComputer !== 'No' || hr.provideRemoteWorkstation !== 'No') && hr.shippingAddress.trim()
      ? ` · Ship To: ${escapeHtml(hr.shippingAddress)}`
      : '';

  return `
<div style="background-color:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="max-width:740px;margin:0 auto;background-color:#ffffff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <!-- Header Bar (#4C4256 Primary Grey with #A0DDCF Turquoise subtitle) -->
    <tr>
      <td style="background-color:${KEITH_PALETTE.primaryGrey};padding:18px 22px;border-bottom:4px solid ${KEITH_PALETTE.primaryGreen};">
        <div style="font-size:18px;font-weight:700;color:#ffffff;margin:0;">KEITH New Hire Onboarding — Dynamic Quest MSP Report</div>
        <div style="font-size:12px;font-weight:600;color:${KEITH_PALETTE.turquoise};margin-top:4px;">
          From: IT@keithteam.com &rarr; To: ${KEITH_DQ_EMAIL} · CC (IT Only): ${KEITH_ONBOARD_IT_CC.join(', ')}
        </div>
      </td>
    </tr>

    <tr>
      <td style="padding:18px 22px;background-color:#ffffff;color:#1f1b24;font-size:13px;line-height:1.55;">
        <!-- Top Summary Table -->
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;font-size:12.5px;margin-bottom:18px;">
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#4C4256;color:#ffffff;font-weight:700;" colspan="2">
              Employee Onboarding Summary · Executed by ${escapeHtml(executedByName || 'KEITH IT')}
            </td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;width:190px;">New Hire &amp; Email</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;"><strong>${escapeHtml(fullName)}</strong> — <strong>${escapeHtml(it.email || 'pending@keithteam.com')}</strong> (alias: <code>${escapeHtml(it.alias || 'pending')}</code>)</td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Title, Certs &amp; Dept</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(hr.professionalTitle || '—')}${certs ? ` (<code>${escapeHtml(certs)}</code>)` : ''} · ${escapeHtml(hr.department)} · <strong>${escapeHtml(hr.employmentType || 'Full-Time')}</strong></td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Orientation &amp; Start</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">Start: <strong>${escapeHtml(hr.startDate || 'TBD')}</strong> · Orientation: <strong>${escapeHtml(hr.orientationMode || 'In-Person')}</strong>${hr.transitionNotes?.trim() ? ` (${escapeHtml(hr.transitionNotes.trim())})` : ''}</td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Location &amp; Supervisor</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(locationText)} · Supervisor: ${escapeHtml(hr.supervisorIsOther ? hr.supervisorOtherText : hr.supervisorName || '—')}</td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">License &amp; Teams Phone</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(bundleLabel)} · Teams: <strong>${escapeHtml(it.teamsPhoneNumber || 'Not Requested')}</strong></td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">HR Intake Submitter</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${escapeHtml(submittedByName)} · Hardware: Computer=${escapeHtml(formatHardwareLine(hr.provideComputer, hr.provideComputerOtherText))}, Remote=${escapeHtml(formatHardwareLine(hr.provideRemoteWorkstation, hr.provideRemoteWorkstationOtherText))}${shippingNote}</td>
          </tr>
        </table>

        <!-- Section 1: KEITH Coral (#FC8473) 6px left border -->
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="margin-bottom:16px;border-collapse:collapse;">
          <tr>
            <td style="border-left:6px solid ${KEITH_PALETTE.coral};background-color:#fff6f4;padding:12px 16px;color:#1f1b24;">
              <div style="font-size:14px;font-weight:700;color:${KEITH_PALETTE.coral};margin-bottom:8px;">
                Section 1 — Action Required by Dynamic Quest (${KEITH_DQ_EMAIL})
              </div>
              <ul style="margin:0;padding-left:18px;color:#1f1b24;">
                ${
                  needsDqLicense
                    ? `<li style="margin-bottom:6px;color:#9a3412;"><strong>M365 License Purchase Needed (Out of Stock):</strong> Purchase &amp; assign <strong>${escapeHtml(bundleLabel)}</strong> for <strong>${escapeHtml(it.email)}</strong>. (KEITH automation watcher will complete Teams Phone &amp; Group finalization automatically once assigned.)</li>`
                    : `<li style="margin-bottom:6px;"><strong>M365 Licensing Verified:</strong> ${escapeHtml(bundleLabel)} already assigned from available inventory. No license purchase required.</li>`
                }
                ${
                  effectiveExcludeKb4
                    ? isCloudOnly
                      ? `<li style="margin-bottom:6px;"><strong>KnowBe4 Security Training:</strong> <strong>EXCLUDED</strong> &mdash; Cloud-only M365 user (no KEITH computer provided). Do not enroll in KnowBe4 campaigns.</li>`
                      : `<li style="margin-bottom:6px;"><strong>KnowBe4 Security Training:</strong> <strong>EXCLUDED</strong> &mdash; Placed in <code>OU=KB4 Exclusions</code>. Do not enroll in KnowBe4 campaigns.</li>`
                    : `<li style="margin-bottom:6px;"><strong>KnowBe4 Security Training:</strong> Enroll <strong>${escapeHtml(it.email)}</strong> under department <strong>${escapeHtml(hr.department)}</strong>.</li>`
                }
                <li style="margin-bottom:6px;"><strong>INKY Email Protection:</strong> Verify INKY protection profile &amp; external mail banners are active for <strong>${escapeHtml(it.email)}</strong>.</li>
                <li style="margin-bottom:6px;"><strong>Kaseya / Spanning M365 Cloud Backup:</strong> Activate Exchange/OneDrive backup seat for <strong>${escapeHtml(it.email)}</strong>.</li>
                ${
                  isCloudOnly
                    ? `<li><strong>Duo MFA:</strong> <strong>Not Required</strong> &mdash; Cloud-only M365 user (no KEITH computer or on-prem Windows AD account; do not enroll in Duo).</li>`
                    : `<li><strong>Duo MFA:</strong> Confirm Duo enrollment synced from on-prem <code>DUO Users</code> AD security group.</li>`
                }
              </ul>
            </td>
          </tr>
        </table>

        <!-- Section 2: Primary Green (#327864) 6px left border -->
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;">
          <tr>
            <td style="border-left:6px solid ${KEITH_PALETTE.primaryGreen};background-color:#f2f8f6;padding:12px 16px;color:#1f1b24;">
              <div style="font-size:14px;font-weight:700;color:${KEITH_PALETTE.primaryGreen};margin-bottom:8px;">
                Section 2 — Completed Automatically by KEITH IT
              </div>
              <ul style="margin:0;padding-left:18px;color:#1f1b24;">
                ${
                  isCloudOnly
                    ? `<li style="margin-bottom:5px;"><strong>Entra ID (Cloud-Only M365):</strong> Created cloud-only Microsoft 365 account directly in Entra ID (no Windows AD account, no <code>DUO Users</code> group)${it.aliasFallbackUsed ? ' (Rule 2 collision fallback applied)' : ''}.</li>`
                    : `<li style="margin-bottom:5px;"><strong>Active Directory &amp; Entra Connect:</strong> Created user in <code>${escapeHtml(it.targetOu)}</code>, added to <code>DUO Users</code>, ran hybrid Entra ID sync${it.aliasFallbackUsed ? ' (Rule 2 collision fallback applied)' : ''}.</li>`
                }
                <li style="margin-bottom:5px;"><strong>M365 Groups (${m365Final.length}):</strong> ${formatListOrNone(m365Final)}</li>
                <li style="margin-bottom:5px;"><strong>Distribution Lists (${hr.distributionLists.length}):</strong> ${formatListOrNone(hr.distributionLists)}</li>
                <li style="margin-bottom:5px;"><strong>Teams Voice Routing:</strong> ${it.teamsPhoneNumber ? `Assigned Operator Connect line <strong>${escapeHtml(it.teamsPhoneNumber)}</strong>` : 'No Teams Phone number requested for this tier.'}</li>
                ${
                  isCloudOnly || !it.addToNoMfaGroup
                    ? `<li><strong>No MFA PC Setup Staging:</strong> Skipped (no KEITH computer workstation setup required).</li>`
                    : `<li><strong>No MFA PC Setup Staging:</strong> Temporarily staged in Entra group <code>No MFA</code> (<code>${KEITH_NO_MFA_GROUP_ID}</code>) until Internal IT completes workstation setup.</li>`
                }
              </ul>
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</div>`.trim();
}

/**
 * Dark-mode-safe KEITH branded HTML email for Dynamic Quest Offboarding.
 */
export function buildDqOffboardingEmailHtml(
  payload: OffboardPayload,
  executedByName: string,
  steps?: ExecStep[],
): string {
  const shared = payload.action === 'ConvertToShared';
  const completedSteps = (steps ?? []).filter((s) => s.status === 'success' || s.status === 'skipped' || s.status === 'warning');

  return `
<div style="background-color:#f4f3f6;padding:12px;font-family:'Segoe UI',Arial,sans-serif;">
  <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="max-width:740px;margin:0 auto;background-color:#ffffff;border:1px solid #d1d5db;border-radius:8px;overflow:hidden;">
    <tr>
      <td style="background-color:${KEITH_PALETTE.primaryGrey};padding:18px 22px;border-bottom:4px solid ${KEITH_PALETTE.coral};">
        <div style="font-size:18px;font-weight:700;color:#ffffff;margin:0;">KEITH Employee Offboarding — Dynamic Quest MSP Report</div>
        <div style="font-size:12px;font-weight:600;color:${KEITH_PALETTE.turquoise};margin-top:4px;">
          From: IT@keithteam.com &rarr; To: ${KEITH_DQ_EMAIL} · CC: ${KEITH_OFFBOARD_DQ_CC.join(', ')}
        </div>
      </td>
    </tr>

    <tr>
      <td style="padding:18px 22px;background-color:#ffffff;color:#1f1b24;font-size:13px;line-height:1.55;">
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;font-size:12.5px;margin-bottom:18px;">
          <tr>
            <td style="padding:8px 12px;border:1px solid #e5e7eb;background-color:#4C4256;color:#ffffff;font-weight:700;" colspan="2">
              Employee Offboarding Summary · Executed by ${escapeHtml(executedByName || payload.submittedBy)}
            </td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;width:190px;">Employee</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;"><strong>${escapeHtml(payload.employeeDisplayName || '—')}</strong> (<code>${escapeHtml(payload.employeeAlias || '—')}@keithteam.com</code>)</td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Mailbox Action</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;"><strong>${shared ? 'Converted to Shared Mailbox' : 'Mailbox Deleted'}</strong> · Backup Policy: <strong>${payload.m365BackupAction === 'Retain' ? 'RETAIN' : 'REMOVE'}</strong></td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Handover &amp; Forwarding</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">Delegates: ${formatListOrNone(payload.delegateAliases)} · Forward To: ${payload.forwardToAlias ? escapeHtml(payload.forwardToAlias) : 'None'}</td>
          </tr>
          <tr>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#f8fafc;color:${KEITH_PALETTE.primaryGrey};font-weight:700;">Out-of-Office Auto-Reply</td>
            <td style="padding:7px 12px;border:1px solid #e5e7eb;background-color:#ffffff;color:#1f1b24;">${shared && payload.setAutoReply ? `Enabled (Contact: ${escapeHtml(payload.replyContactName || payload.replyContactAlias || 'Custom')})` : 'Off'}</td>
          </tr>
        </table>

        <!-- Section 1: KEITH Coral (#FC8473) -->
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="margin-bottom:16px;border-collapse:collapse;">
          <tr>
            <td style="border-left:6px solid ${KEITH_PALETTE.coral};background-color:#fff6f4;padding:12px 16px;color:#1f1b24;">
              <div style="font-size:14px;font-weight:700;color:${KEITH_PALETTE.coral};margin-bottom:8px;">
                Section 1 — Action Required by Dynamic Quest (${KEITH_DQ_EMAIL})
              </div>
              <ul style="margin:0;padding-left:18px;color:#1f1b24;">
                <li style="margin-bottom:6px;"><strong>KnowBe4 (KB4):</strong> Remove / archive <code>${escapeHtml(payload.employeeAlias)}@keithteam.com</code> from active training and phishing campaigns.</li>
                <li style="margin-bottom:6px;"><strong>INKY Email Protection:</strong> Remove <code>${escapeHtml(payload.employeeAlias)}@keithteam.com</code> active user profile/seat in INKY.</li>
                <li style="margin-bottom:6px;"><strong>Kaseya / Spanning M365 Cloud Backup:</strong> ${shared ? '<strong style="color:#327864;">RETAIN</strong> — Converted to Shared Mailbox; keep backup history intact.' : '<strong>REMOVE</strong> — Flagged for seat license removal.'}</li>
                <li><strong>Duo MFA:</strong> Confirm account deactivation in Duo (removed from on-prem <code>DUO Users</code> security group).</li>
              </ul>
            </td>
          </tr>
        </table>

        <!-- Section 2: Primary Green (#327864) -->
        <table role="presentation" cellpadding="0" cellspacing="0" width="100%" style="border-collapse:collapse;">
          <tr>
            <td style="border-left:6px solid ${KEITH_PALETTE.primaryGreen};background-color:#f2f8f6;padding:12px 16px;color:#1f1b24;">
              <div style="font-size:14px;font-weight:700;color:${KEITH_PALETTE.primaryGreen};margin-bottom:8px;">
                Section 2 — Completed Automatically by KEITH IT
              </div>
              ${
                completedSteps.length > 0
                  ? `<ul style="margin:0;padding-left:18px;color:#1f1b24;">
                      ${completedSteps.map((s) => `<li style="margin-bottom:4px;"><strong>${escapeHtml(s.title)}:</strong> ${escapeHtml(s.result || s.description)}</li>`).join('')}
                     </ul>`
                  : `<ul style="margin:0;padding-left:18px;color:#1f1b24;">
                      <li style="margin-bottom:4px;">On-Prem AD disabled, moved to <code>OU=Disabled Users,DC=kaai,DC=local</code>, and removed from <code>DUO Users</code>.</li>
                      <li style="margin-bottom:4px;">M365 sign-in blocked, sessions/tokens revoked, Teams Phone unassigned, DLs &amp; M365 Groups cleaned up.</li>
                      <li>${shared ? 'Mailbox converted to Shared Mailbox and hidden from GAL with licenses unassigned.' : 'Mailbox & licenses deprovisioned.'}</li>
                     </ul>`
              }
            </td>
          </tr>
        </table>
      </td>
    </tr>
  </table>
</div>`.trim();
}
