/**
 * KeithOffboardModal.tsx
 * ---------------------------------------------------------------------------
 * KEITH Employee Offboarding — portable, self-contained module.
 *
 * This single file is designed to be copied verbatim into the main
 * Google AI Studio "KEITH IT Dashboard". It depends only on:
 *   - react
 *   - lucide-react
 *   - @google/genai (lazy-loaded, only when a Gemini API key is configured)
 *   - Tailwind CSS (utility classes; arbitrary-value colors are used so no
 *     tailwind theme extension is required in the host project)
 *
 * Micro-Phase M1 scope: types, fallback directory data, and the modal shell
 * (header bar, submitter selector, execution-target mode switch).
 * Micro-Phase M2 scope: 2-column body with the 5-question offboarding form,
 * state guardrails/validation, and dynamic footer submit state.
 * Micro-Phase M3 scope: closed validation gaps (empty handover options, empty
 * custom auto-reply, past scheduled time), typo-proof auto-reply HTML builder
 * with live preview, webhook JSON payload inspector, and the AI Quick-Fill
 * panel (Gemini when a key is configured, local rules parser otherwise).
 * Micro-Phase M4 scope: 9-step execution tracker (Dry-Run simulation), Live
 * Keith-DC01 webhook POST with status/error feedback, persistent Scheduled &
 * Recent Jobs queue (localStorage `keith_offboard_jobs`), and the "Copy Ticket
 * Time-Entry Note" audit summary.
 * Micro-Phase M4.1: Live "Schedule Offboarding" POSTs to Keith-DC01 (which
 * registers a Windows Scheduled Task), Email-Only users skip AD steps 1–2, an
 * inline confirmation gates every Live webhook POST, and Azure Automation
 * webhook URLs are always routed through the same-origin `/api/offboard` proxy.
 * Micro-Phase M4.2: "Cancel on Keith-DC01" (action 'CancelScheduled') for
 * server-side scheduled jobs, `inline` rendering for embedding in the Google AI
 * Studio IT Dashboard, and a direct `no-cors` Azure Automation fallback when the
 * `/api/offboard` proxy doesn't exist on the host.
 * ---------------------------------------------------------------------------
 */

import { useEffect, useId, useMemo, useRef, useState, type ReactNode } from 'react';
import {
  Archive,
  CalendarClock,
  Check,
  ChevronDown,
  Circle,
  CircleCheck,
  CircleMinus,
  CircleX,
  ClipboardCopy,
  Clock,
  History,
  ListChecks,
  Play,
  Send,
  Eraser,
  FileText,
  FlaskConical,
  Forward,
  Info,
  LoaderCircle,
  Mail,
  MailX,
  MessageSquareText,
  Radio,
  RotateCcw,
  Search,
  ServerCog,
  ShieldCheck,
  Sparkles,
  Trash2,
  TriangleAlert,
  UserMinus,
  Users,
  WandSparkles,
  X,
  Zap,
} from 'lucide-react';
import type { PortalSubmissionRecord } from '../types/portal';
import { buildDqOffboardingEmailHtml } from '../utils/keithPortalBuilders';

/* ========================================================================== */
/*  Types                                                                     */
/* ========================================================================== */

/** Minimal Entra ID (Azure AD) user record used by the offboarding picker. */
export interface EntraUser {
  id: string;
  displayName: string;
  mail: string;
  alias: string;
  jobTitle: string;
  department: string;
  isDirSynced: boolean;
}

/** Payload sent to the Keith-DC01 webhook (or simulated in Dry-Run mode). */
export interface OffboardPayload {
  employeeAlias: string;
  employeeDisplayName: string;
  action: 'ConvertToShared' | 'DeleteMailbox';
  m365BackupAction: 'Retain' | 'Remove';
  forwardToAlias: string;
  delegateAliases: string[];
  setAutoReply: boolean;
  replyContactAlias: string;
  replyContactName: string;
  replyContactTitle: string;
  replyContactEmail: string;
  useCustomAutoReply: boolean;
  customAutoReply: string;
  executionMode: 'Immediate' | 'Scheduled';
  scheduledTime: string;
  submittedBy: string;
}

/** Exact JSON body POSTed to Keith-DC01: the payload plus the rendered auto-reply HTML. */
export type OffboardWebhookBody = OffboardPayload & {
  /** Final auto-reply HTML that Keith-DC01 will apply; empty when no auto-reply is set. */
  autoReplyHtmlPreview: string;
};

/** Where a submission is routed: local simulation or the live on-prem webhook. */
export type OffboardRunMode = 'DryRun' | 'LiveWebhook';

/** Form-only flags that are not represented in the payload but matter for validation. */
export interface OffboardFormFlags {
  /** Q4 "Grant Delegate Access" checkbox state. */
  grantDelegates: boolean;
  /** Q4 "Forward Incoming Emails To" checkbox state. */
  forwardEnabled: boolean;
}

/** Normalized result of AI / rules-based extraction from a ticket or SAR form. */
export interface QuickFillResult {
  employeeAlias: string;
  action: OffboardPayload['action'];
  delegateAliases: string[];
  forwardToAlias: string;
  setAutoReply: boolean;
  replyContactAlias: string;
  useCustomAutoReply: boolean;
  customAutoReply: string;
  executionMode: OffboardPayload['executionMode'];
  scheduledTime: string;
  /** Warnings / assumptions the reviewer should double-check. */
  notes: string[];
}

/* ========================================================================== */
/*  Constants                                                                 */
/* ========================================================================== */

/** KEITH brand palette. */
export const KEITH_COLORS = {
  primaryGrey: '#4C4256',
  primaryGreen: '#327864',
} as const;

/** Main office line printed in the standard auto-reply signature. */
export const KEITH_MAIN_OFFICE_PHONE = '954.788.3400';

/** Gemini model used by AI Quick-Fill. */
export const KEITH_QUICKFILL_MODEL = 'gemini-2.5-flash';

/** Sample ticket text for the "Load Sample Ticket" button. */
export const KEITH_SAMPLE_TICKET =
  'Please offboard Jonathan Fabelo (AD & Email). Convert to a Shared Mailbox, grant mailbox delegation to Kerry Singh, and enable the default KEITH auto-reply listing Kerry Singh as the contact.';

const GEMINI_TIMEOUT_MS = 20_000;

/** Built-in directory used when Microsoft Graph / Entra lookup is unavailable. */
export const FALLBACK_KEITH_USERS: EntraUser[] = [
  {
    id: '7c1e2a4b-3f5d-4e8a-9b21-0a6f1c2d3e01',
    displayName: 'Jonathan Fabelo',
    mail: 'jfabelo@keithteam.com',
    alias: 'jfabelo',
    jobTitle: 'Senior Inspector - CEI',
    department: 'CEI',
    isDirSynced: true,
  },
  {
    id: '2b9d4f6e-8a1c-4d3b-b5e7-1f2a3c4d5e02',
    displayName: 'Kerry Singh',
    mail: 'ksingh@keithteam.com',
    alias: 'ksingh',
    jobTitle: 'Director of CEI',
    department: 'CEI',
    isDirSynced: true,
  },
  {
    id: '5e3a7c9b-1d2f-4a6e-8c4b-2a3b4c5d6e03',
    displayName: 'Alexis Morales',
    mail: 'amorales@keithteam.com',
    alias: 'amorales',
    jobTitle: 'Director of Technology',
    department: 'IT',
    isDirSynced: true,
  },
  {
    id: '9a4c6e8d-2b3f-4c7a-9d5e-3b4c5d6e7f04',
    displayName: 'Doyle English',
    mail: 'denglish@keithteam.com',
    alias: 'denglish',
    jobTitle: 'IT System Specialist',
    department: 'IT',
    isDirSynced: true,
  },
  {
    id: '1f6b8d2a-4c5e-4b9f-a1d3-4c5d6e7f8a05',
    displayName: 'Julia Werthaiser',
    mail: 'jwerthaiser@keithteam.com',
    alias: 'jwerthaiser',
    jobTitle: 'HR Manager',
    department: 'Human Resources',
    isDirSynced: true,
  },
];

/** Accounts permitted to submit offboarding requests (mock "logged-in" identity). */
export const KEITH_SUBMITTERS: readonly string[] = [
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'IT@keithteam.com',
  'jwerthaiser@keithteam.com',
];

/** Pinned submitter accounts always shown at the top of the Logged-in Submitter selector. */
export const PINNED_KEITH_SUBMITTERS: readonly string[] = [
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'IT@keithteam.com',
];

/** Live AD/Entra directory endpoints on Keith-DC01 (same-origin relative first). */
export const KEITH_USERS_PROXY_URL = '/api/users';
export const KEITH_USERS_DIRECT_URL = 'https://keith-dc01:8765/api/users';
const USERS_FETCH_TIMEOUT_MS = 12_000;

function isSameOriginHttpsPortal(): boolean {
  if (typeof window === 'undefined') return false;
  const host = window.location.hostname.toLowerCase();
  return host === 'keith-dc01' || host === 'keith-dc01.kaai.local' || window.location.protocol === 'https:';
}

/** Raw user shape returned by `GET /api/users` on Keith-DC01. */
export interface KeithRawDirectoryUser {
  id?: string;
  alias?: string;
  name?: string;
  displayName?: string;
  email?: string;
  mail?: string;
  title?: string;
  jobTitle?: string;
  department?: string;
  source?: string;
  isDirSynced?: boolean;
}

/** Normalizes a raw directory payload from Keith-DC01 (`/api/users`) into `EntraUser[]`. */
export function normalizeKeithDirectory(payload: unknown): EntraUser[] {
  const list: unknown[] = Array.isArray(payload)
    ? payload
    : payload && typeof payload === 'object'
      ? Array.isArray((payload as { users?: unknown }).users)
        ? ((payload as { users: unknown[] }).users)
        : Array.isArray((payload as { value?: unknown }).value)
          ? ((payload as { value: unknown[] }).value)
          : Array.isArray((payload as { data?: unknown }).data)
            ? ((payload as { data: unknown[] }).data)
            : []
      : [];

  const seen = new Set<string>();
  const out: EntraUser[] = [];

  for (const item of list) {
    if (!item || typeof item !== 'object') continue;
    const raw = item as KeithRawDirectoryUser;
    const rawEmail = String(raw.mail ?? raw.email ?? '').trim();
    const derivedAlias = rawEmail.includes('@') ? rawEmail.split('@')[0].trim() : '';
    const alias = String(raw.alias ?? derivedAlias).trim();
    if (!alias) continue;
    const key = alias.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);

    const displayName = String(raw.displayName ?? raw.name ?? alias).trim() || alias;
    const mail = rawEmail || `${alias}@keithteam.com`;
    const jobTitle = String(raw.jobTitle ?? raw.title ?? '').trim() || 'Employee';
    const department = String(raw.department ?? '').trim() || 'KEITH';
    const source = String(raw.source ?? '').trim();
    const isDirSynced =
      typeof raw.isDirSynced === 'boolean'
        ? raw.isDirSynced
        : source
          ? !/^(?:cloud|entra[-_ ]?only|email[-_ ]?only|m365[-_ ]?only|exo[-_ ]?only)$/i.test(source)
          : true;

    out.push({
      id: String(raw.id ?? alias),
      displayName,
      mail,
      alias,
      jobTitle,
      department,
      isDirSynced,
    });
  }

  return out;
}

/**
 * Fetches the live KEITH employee directory from `/api/users`, falling back to
 * `https://keith-dc01:8765/api/users` only when running off-origin over non-HTTPS dev.
 */
export async function fetchKeithDirectory(refresh = false): Promise<{ users: EntraUser[]; endpoint: string }> {
  const suffix = refresh ? '?refresh=1' : '';
  const candidates = isSameOriginHttpsPortal()
    ? [`${KEITH_USERS_PROXY_URL}${suffix}`]
    : [`${KEITH_USERS_PROXY_URL}${suffix}`, `${KEITH_USERS_DIRECT_URL}${suffix}`];
  let lastError = 'Unreachable';

  for (const url of candidates) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), USERS_FETCH_TIMEOUT_MS);
    try {
      const res = await fetch(url, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        cache: 'no-store',
        signal: controller.signal,
      });
      if (!res.ok) {
        lastError = `HTTP ${res.status} from ${url}`;
        continue;
      }
      const ct = res.headers.get('content-type') ?? '';
      const text = await res.text();
      if (/text\/html/i.test(ct) || /^\s*<!doctype html/i.test(text)) {
        lastError = `HTML fallback from ${url}`;
        continue;
      }
      const parsed = JSON.parse(text) as unknown;
      const users = normalizeKeithDirectory(parsed);
      if (users.length > 0) {
        return { users, endpoint: url };
      }
      lastError = `Empty directory from ${url}`;
    } catch (err) {
      lastError = err instanceof Error ? err.message : String(err);
    } finally {
      clearTimeout(timer);
    }
  }

  throw new Error(lastError);
}

/* ========================================================================== */
/*  Pure helpers — time                                                       */
/* ========================================================================== */

const pad2 = (n: number) => String(n).padStart(2, '0');

/** Formats a Date as a `datetime-local` value (local time, minute precision). */
export function toLocalInputValue(d: Date): string {
  return `${d.getFullYear()}-${pad2(d.getMonth() + 1)}-${pad2(d.getDate())}T${pad2(d.getHours())}:${pad2(d.getMinutes())}`;
}

function formatScheduled(value: string): string {
  const t = new Date(value);
  if (!value || Number.isNaN(t.getTime())) return value;
  return t.toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' });
}

/* ========================================================================== */
/*  Pure helpers — auto-reply HTML                                            */
/* ========================================================================== */

function escapeHtml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');
}

/** Trims and collapses internal whitespace so injected values can never introduce double spaces. */
const cleanValue = (s: string) => (s ?? '').replace(/\s+/g, ' ').trim();

/**
 * Builds the auto-reply HTML. The standard template hard-codes a space on both
 * sides of every injected value, so concatenation typos (e.g. "toKerry Singh")
 * and unreplaced placeholders ("EMPLOYEE NAME" / "FORWARD NAME") are impossible.
 * All injected values are HTML-escaped.
 */
export function buildKeithAutoReplyHtml(
  empName: string,
  contactName: string,
  contactTitle: string,
  contactEmail: string,
  useCustom: boolean,
  customText: string,
): string {
  if (useCustom) {
    return (customText ?? '')
      .trim()
      .split(/\r?\n/)
      .map((line) => escapeHtml(line.replace(/[^\S\r\n]+/g, ' ').trim()))
      .join('<br/>\n');
  }
  const emp = escapeHtml(cleanValue(empName));
  const contact = escapeHtml(cleanValue(contactName));
  const title = escapeHtml(cleanValue(contactTitle) || 'KEITH Team');
  const email = escapeHtml(cleanValue(contactEmail));
  return [
    `You are receiving this automated response because ${emp} is no longer with KEITH. Your email has been forwarded to ${contact} and will be directed to the best KEITH team member to assist you. Thank you for working with us during this transition.<br/><br/>`,
    `${contact}<br/>`,
    `${title}<br/>`,
    `${email}<br/>`,
    `O - ${KEITH_MAIN_OFFICE_PHONE}`,
  ].join('\n');
}

/**
 * Checks rendered auto-reply HTML for raw placeholders/template tokens and, for
 * the standard template, spacing defects around injected names. Returns a list
 * of issues (empty = verified).
 */
export function verifyAutoReplyHtml(
  html: string,
  standard?: { empName: string; contactName: string },
): string[] {
  const issues: string[] = [];
  const text = html.replace(/<br\s*\/?>/gi, '\n');
  if (/\b(?:EMPLOYEE NAME|FORWARD NAME|CONTACT NAME|CONTACT TITLE|CONTACT EMAIL)\b/.test(text)) {
    issues.push('Unreplaced template placeholder (e.g. "EMPLOYEE NAME") found.');
  }
  if (/\$\{|\{\{|\}\}|\bundefined\b|\bnull\b|\bNaN\b/.test(text)) {
    issues.push('Raw template token (e.g. "${...}", "{{...}}", "undefined") found.');
  }
  if (standard) {
    if (/[^\S\n]{2,}/.test(text)) issues.push('Double space found.');
    if (/[^\S\n]+[.,!?;](?=\s|$)/.test(text)) issues.push('Space before punctuation found.');
    if (/[a-z][.!?][A-Z]/.test(text)) issues.push('Missing space after a sentence.');
    const emp = escapeHtml(cleanValue(standard.empName));
    const contact = escapeHtml(cleanValue(standard.contactName));
    if (!emp || !html.includes(`because ${emp} is no longer`)) issues.push('Employee name is missing or not spaced correctly.');
    if (!contact || !html.includes(`forwarded to ${contact} and will`)) issues.push('Contact name is missing or not spaced correctly.');
  }
  return issues;
}

/** Lists the inputs still needed before an auto-reply can be rendered. */
export function getAutoReplyMissingInputs(p: OffboardPayload): string[] {
  if (!p.setAutoReply) return [];
  if (p.useCustomAutoReply) return p.customAutoReply.trim() ? [] : ['Q5 custom message'];
  const missing: string[] = [];
  if (!p.employeeDisplayName.trim()) missing.push('Q1 employee');
  if (!p.replyContactAlias.trim()) missing.push('Q5 contact person');
  return missing;
}

/** Builds the exact JSON body that will be POSTed to Keith-DC01. */
export function buildOffboardWebhookBody(p: OffboardPayload): OffboardWebhookBody {
  const ready = p.setAutoReply && getAutoReplyMissingInputs(p).length === 0;
  return {
    ...p,
    autoReplyHtmlPreview: ready
      ? buildKeithAutoReplyHtml(
          p.employeeDisplayName,
          p.replyContactName,
          p.replyContactTitle,
          p.replyContactEmail,
          p.useCustomAutoReply,
          p.customAutoReply,
        )
      : '',
  };
}

/* ========================================================================== */
/*  Validation                                                                */
/* ========================================================================== */

/**
 * Returns a list of human-readable blockers, in form order. An empty array
 * means the payload is ready to submit.
 */
export function validateOffboardPayload(
  p: OffboardPayload,
  flags: OffboardFormFlags,
  now: number = Date.now(),
): string[] {
  const blockers: string[] = [];
  const isShared = p.action === 'ConvertToShared';

  // Q1
  if (!p.employeeAlias.trim()) blockers.push('Q1 — Select the employee to offboard.');

  // Q2 (Gap 3: must be non-empty AND strictly in the future)
  if (p.executionMode === 'Scheduled') {
    if (!p.scheduledTime) {
      blockers.push('Q2 — Choose a scheduled execution time, or switch to "Run Immediately".');
    } else {
      const t = new Date(p.scheduledTime).getTime();
      if (!Number.isFinite(t) || t <= now) blockers.push('Q2 — The scheduled time must be in the future.');
    }
  }

  // Q4 (Gap 1: a checked handover option must have a value)
  if (isShared && flags.grantDelegates && p.delegateAliases.length === 0) {
    blockers.push('Q4 — Add at least one delegate, or uncheck "Grant Delegate Access".');
  }
  if (isShared && flags.forwardEnabled && p.forwardToAlias.trim().length === 0) {
    blockers.push('Q4 — Choose a forwarding recipient, or uncheck "Forward Incoming Emails To".');
  }

  // Q5 (Gap 2: template-specific requirement)
  if (p.setAutoReply) {
    if (p.useCustomAutoReply) {
      if (p.customAutoReply.trim().length === 0) blockers.push('Q5 — Enter the custom auto-reply message.');
    } else if (p.replyContactAlias.trim().length === 0) {
      blockers.push('Q5 — Select the contact person for the Standard KEITH template.');
    }
    const body = buildOffboardWebhookBody(p);
    if (body.autoReplyHtmlPreview) {
      const issues = verifyAutoReplyHtml(
        body.autoReplyHtmlPreview,
        p.useCustomAutoReply ? undefined : { empName: p.employeeDisplayName, contactName: p.replyContactName },
      );
      if (issues.length) blockers.push(`Q5 — Auto-reply check failed: ${issues[0]}`);
    }
  }
  return blockers;
}

/* ========================================================================== */
/*  AI Quick-Fill — extraction                                                */
/* ========================================================================== */

const escapeRegExp = (s: string) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
const unique = <T,>(xs: T[]) => [...new Set(xs)];

/** Resolves an alias, email, display name, or "Last, First" to a directory alias ('' if unknown). */
function resolveUserRef(ref: string, users: EntraUser[]): string {
  const r = ref.trim().toLowerCase().replace(/\s+/g, ' ');
  if (!r) return '';
  const lastFirst = r.includes(',') ? r.split(',').map((s) => s.trim()).reverse().join(' ') : r;
  const hit = users.find(
    (u) =>
      u.alias.toLowerCase() === r ||
      u.mail.toLowerCase() === r ||
      u.mail.toLowerCase().split('@')[0] === r ||
      u.displayName.toLowerCase() === r ||
      u.displayName.toLowerCase() === lastFirst,
  );
  return hit?.alias ?? '';
}

/**
 * Validates and normalizes raw extraction output (from Gemini or the local
 * parser) against the directory, applying the same guardrails as the form.
 */
function normalizeQuickFill(raw: unknown, users: EntraUser[], notes: string[] = []): QuickFillResult {
  const r = (raw && typeof raw === 'object' ? raw : {}) as Record<string, unknown>;
  const str = (v: unknown) => (typeof v === 'string' ? v.trim() : '');
  const resolve = (v: unknown, label: string) => {
    const s = str(v);
    if (!s) return '';
    const alias = resolveUserRef(s, users);
    if (!alias) notes.push(`${label} "${s}" is not in the directory — left blank.`);
    return alias;
  };

  const employeeAlias = resolve(r.employeeAlias, 'Employee');
  const action: OffboardPayload['action'] = r.action === 'DeleteMailbox' ? 'DeleteMailbox' : 'ConvertToShared';
  let delegateAliases = unique(
    (Array.isArray(r.delegateAliases) ? r.delegateAliases : []).map((v) => resolve(v, 'Delegate')).filter(Boolean),
  );
  let forwardToAlias = resolve(r.forwardToAlias, 'Forwarding recipient');
  let setAutoReply = r.setAutoReply === true;
  let replyContactAlias = resolve(r.replyContactAlias, 'Auto-reply contact');
  let useCustomAutoReply = r.useCustomAutoReply === true;
  let customAutoReply = str(r.customAutoReply);

  if (!employeeAlias) notes.push('No employee from the directory was recognized — select one in Q1.');

  // The employee can never be their own delegate / forward target / contact.
  if (employeeAlias) {
    if (delegateAliases.includes(employeeAlias)) {
      delegateAliases = delegateAliases.filter((a) => a !== employeeAlias);
      notes.push('Removed the offboarded employee from the delegate list.');
    }
    if (forwardToAlias === employeeAlias) {
      forwardToAlias = '';
      notes.push('Removed the offboarded employee as forwarding recipient.');
    }
    if (replyContactAlias === employeeAlias) {
      replyContactAlias = '';
      notes.push('Removed the offboarded employee as auto-reply contact.');
    }
  }

  if (useCustomAutoReply && !customAutoReply) {
    useCustomAutoReply = false;
    notes.push('A custom auto-reply was requested but no message text was found — using the Standard KEITH template.');
  }
  if (!setAutoReply) {
    replyContactAlias = '';
    useCustomAutoReply = false;
    customAutoReply = '';
  }

  // Guardrail: deleting the mailbox makes Q4/Q5 inapplicable.
  if (action === 'DeleteMailbox') {
    if (delegateAliases.length || forwardToAlias || setAutoReply) {
      notes.push('Mailbox deletion requested — delegation, forwarding and auto-reply instructions were ignored.');
    }
    delegateAliases = [];
    forwardToAlias = '';
    setAutoReply = false;
    replyContactAlias = '';
    useCustomAutoReply = false;
    customAutoReply = '';
  }

  const executionMode: OffboardPayload['executionMode'] = r.executionMode === 'Scheduled' ? 'Scheduled' : 'Immediate';
  const iso = str(r.scheduledTime).match(/^(\d{4}-\d{2}-\d{2})[T ](\d{2}:\d{2})/);
  const scheduledTime = executionMode === 'Scheduled' && iso ? `${iso[1]}T${iso[2]}` : '';
  if (executionMode === 'Scheduled' && !scheduledTime) {
    notes.push('Scheduling was requested but no valid date/time was found — choose a time in Q2.');
  }

  return {
    employeeAlias,
    action,
    delegateAliases,
    forwardToAlias,
    setAutoReply,
    replyContactAlias,
    useCustomAutoReply,
    customAutoReply,
    executionMode,
    scheduledTime,
    notes: unique(notes),
  };
}

const MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];

/** Best-effort date/time extraction for the local parser. */
function parseScheduleFromText(text: string, now: Date): { value: string; note?: string } | null {
  let y: number | undefined;
  let mo = 0;
  let d = 0;
  let hh = 17;
  let mm = 0;
  let timeFound = false;
  let m: RegExpMatchArray | null;

  if ((m = text.match(/\b(\d{4})-(\d{1,2})-(\d{1,2})(?:[T\s](\d{1,2}):(\d{2}))?/))) {
    y = +m[1];
    mo = +m[2];
    d = +m[3];
    if (m[4]) {
      hh = +m[4];
      mm = +m[5];
      timeFound = true;
    }
  } else if ((m = text.match(/\b(\d{1,2})\/(\d{1,2})\/(\d{4}|\d{2})\b/))) {
    mo = +m[1];
    d = +m[2];
    y = +m[3] < 100 ? 2000 + +m[3] : +m[3];
  } else if ((m = text.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s*(\d{4}))?/i))) {
    mo = MONTHS.indexOf(m[1].toLowerCase()) + 1;
    d = +m[2];
    y = m[3] ? +m[3] : now.getFullYear();
    if (!m[3] && new Date(y, mo - 1, d, 23, 59) < now) y += 1;
  } else if (/\btomorrow\b/i.test(text)) {
    const t = new Date(now);
    t.setDate(t.getDate() + 1);
    y = t.getFullYear();
    mo = t.getMonth() + 1;
    d = t.getDate();
  } else if (/\b(?:today|tonight)\b/i.test(text)) {
    y = now.getFullYear();
    mo = now.getMonth() + 1;
    d = now.getDate();
  }
  if (y === undefined) return null;

  if (!timeFound) {
    const ampm = text.match(/\b(\d{1,2})(?::(\d{2}))?\s*([ap])\.?\s?m\b\.?/i);
    const h24 = text.match(/(?:^|[^\w:])([01]?\d|2[0-3]):([0-5]\d)\b/);
    if (ampm) {
      hh = (+ampm[1] % 12) + (ampm[3].toLowerCase() === 'p' ? 12 : 0);
      mm = ampm[2] ? +ampm[2] : 0;
      timeFound = true;
    } else if (h24) {
      hh = +h24[1];
      mm = +h24[2];
      timeFound = true;
    } else if (/\bnoon\b/i.test(text)) {
      hh = 12;
      timeFound = true;
    } else if (/\b(?:eod|end of (?:the )?day|close of business|cob)\b/i.test(text)) {
      hh = 17;
      timeFound = true;
    }
  }

  const dt = new Date(y, mo - 1, d, hh, mm);
  if (Number.isNaN(dt.getTime()) || dt.getMonth() !== mo - 1 || dt.getDate() !== d) return null;
  return {
    value: toLocalInputValue(dt),
    note: timeFound ? undefined : 'No time was found in the ticket — the scheduled time defaulted to 5:00 PM.',
  };
}

type MentionCategory = 'employee' | 'delegate' | 'forward' | 'contact';

const QUICKFILL_KEYWORDS: [MentionCategory, RegExp][] = [
  [
    'employee',
    /\b(?:offboard(?:ing|ed)?|terminat(?:e|ed|ion|ing)|separat(?:e|ed|ion|ing)|last day|resign(?:ed|ation|ing)?|leaving|departure|depart(?:ed|ing)|exit(?:ing)?)\b/gi,
  ],
  [
    'delegate',
    /\b(?:delegat(?:e|es|ed|ion|ions)|full[- ]access|send[- ]as|mailbox access|access to (?:the|his|her|their) (?:mail ?box|email|inbox))\b/gi,
  ],
  ['forward', /\b(?:forward(?:ed|ing|s)?|redirect(?:ed|ing|s)?)\b/gi],
  [
    'contact',
    /\b(?:auto[- ]?repl(?:y|ies)|out[- ]of[- ](?:the[- ])?office|ooo|automatic repl(?:y|ies)|point of contact|contact(?: person)?|listing|listed)\b/gi,
  ],
];

function splitRanges(text: string, boundary: RegExp): [number, number][] {
  const ranges: [number, number][] = [];
  let start = 0;
  for (const m of text.matchAll(boundary)) {
    const idx = m.index ?? 0;
    ranges.push([start, idx]);
    start = idx + m[0].length;
  }
  ranges.push([start, text.length]);
  return ranges;
}

const rangeIndexOf = (ranges: [number, number][], pos: number) => ranges.findIndex(([s, e]) => pos >= s && pos < e);

/**
 * Deterministic, offline rules-based extractor. Used when no Gemini key is
 * configured or the Gemini call fails.
 */
export function extractOffboardFieldsLocally(text: string, users: EntraUser[], now: Date = new Date()): QuickFillResult {
  const notes: string[] = [];

  // 1) Find every directory-user mention (display name, email, or alias).
  type Mention = { alias: string; start: number; end: number };
  const raw: Mention[] = [];
  for (const u of users) {
    const patterns = [escapeRegExp(u.mail), escapeRegExp(u.displayName).replace(/\s+/g, '\\s+'), `\\b${escapeRegExp(u.alias)}\\b`];
    for (const p of patterns) {
      for (const m of text.matchAll(new RegExp(p, 'gi'))) {
        const start = m.index ?? 0;
        raw.push({ alias: u.alias, start, end: start + m[0].length });
      }
    }
  }
  raw.sort((a, b) => a.start - b.start || b.end - a.end);
  const mentions: Mention[] = [];
  for (const m of raw) {
    const last = mentions[mentions.length - 1];
    if (!last || m.start >= last.end) mentions.push(m);
  }

  // 2) Categorize each mention by the nearest role keyword in the same clause.
  const hits = QUICKFILL_KEYWORDS.flatMap(([cat, re]) =>
    [...text.matchAll(re)].map((m) => ({ cat, start: m.index ?? 0, end: (m.index ?? 0) + m[0].length })),
  );
  const clauses = splitRanges(text, /[,;]|\band\b|\balso\b|\bthen\b|[.!?](?=\s|$)|\n/gi);
  const sentences = splitRanges(text, /[.!?](?=\s|$)|\n/g);
  const cats: (MentionCategory | undefined)[] = [];
  mentions.forEach((m, i) => {
    const after = text.slice(m.end, m.end + 60);
    let cat: MentionCategory | undefined;
    if (/^\s*(?:\([^)]*\)\s*)?(?:as|is)\s+(?:the\s+)?(?:main\s+|primary\s+)?(?:point\s+of\s+)?contact\b/i.test(after)) {
      cat = 'contact';
    } else {
      const [cs, ce] = clauses[rangeIndexOf(clauses, m.start)] ?? [0, text.length];
      const inClause = hits.filter((h) => h.start >= cs && h.end <= ce);
      cat = inClause.filter((h) => h.end <= m.start).pop()?.cat ?? inClause.find((h) => h.start >= m.end)?.cat;
      // A bare name right after another one in the same sentence continues that list ("to Kerry and Alexis").
      if (!cat && i > 0 && rangeIndexOf(sentences, mentions[i - 1].start) === rangeIndexOf(sentences, m.start)) {
        cat = cats[i - 1];
      }
    }
    cats.push(cat);
  });
  const firstOf = (c: MentionCategory) => mentions.find((_, i) => cats[i] === c)?.alias ?? '';
  const employeeAlias = firstOf('employee') || mentions.find((_, i) => cats[i] === undefined)?.alias || '';

  // 3) Mailbox action (ambiguous / negated deletes fall back to the safer Shared option).
  const deleteNegated = /\b(?:no|not|don't|do not|never)\s+(?:delete|remove|purge)\b/i.test(text);
  const wantsDelete =
    !deleteNegated &&
    /\b(?:delete|remove|purge|deprovision)\b[^.\n]{0,40}\bmail ?box\b|\bmail ?box\b[^.\n]{0,25}\b(?:deleted|removed|purged)\b/i.test(text);
  const wantsShared = /\bshared mail ?box\b|\bconvert(?:ed|ing)?\b[^.\n]{0,30}\bshared\b/i.test(text);
  let action: OffboardPayload['action'] = 'ConvertToShared';
  if (wantsDelete && !wantsShared) action = 'DeleteMailbox';
  if (wantsDelete && wantsShared) notes.push('Ticket mentions both deleting and converting the mailbox — defaulted to Convert to Shared.');
  if (!wantsDelete && !wantsShared) notes.push('No mailbox action found — defaulted to Convert to Shared (recommended).');

  // 4) Auto-reply.
  const mentionsAutoReply = /\bauto[- ]?repl|\bout[- ]of[- ](?:the[- ])?office\b|\booo\b|\bautomatic repl/i.test(text);
  const autoReplyNegated =
    /\b(?:no|not|don't|do not|without|skip|disable)\s+(?:an?\s+|the\s+|any\s+|set\s+(?:up\s+)?(?:an?\s+)?)?(?:auto[- ]?repl|out[- ]of[- ]office|automatic repl|ooo)/i.test(
      text,
    );
  const setAutoReply = mentionsAutoReply && !autoReplyNegated;
  const quoted = text.match(/(?:message|repl(?:y|ies)|say(?:ing|s)?|read(?:ing|s)?|text)\s*(?:of|:|should\s+(?:say|read)|saying|reading)?\s*["“]([^"”]{10,})["”]/i);
  const useCustomAutoReply = setAutoReply && !!quoted;
  if (setAutoReply && !quoted && /\bcustom\b/i.test(text)) {
    notes.push('A custom auto-reply was mentioned but no quoted message was found — using the Standard KEITH template.');
  }

  // 5) Timing.
  let executionMode: OffboardPayload['executionMode'] = 'Immediate';
  let scheduledTime = '';
  const immediate = /\b(?:immediately|asap|right away|right now)\b/i.test(text);
  const sched = immediate ? null : parseScheduleFromText(text, now);
  if (sched) {
    executionMode = 'Scheduled';
    scheduledTime = sched.value;
    notes.push(`Detected a scheduled time of ${formatScheduled(sched.value)} — please verify.`);
    if (sched.note) notes.push(sched.note);
  }

  return normalizeQuickFill(
    {
      employeeAlias,
      action,
      delegateAliases: unique(mentions.filter((_, i) => cats[i] === 'delegate').map((m) => m.alias)),
      forwardToAlias: firstOf('forward'),
      setAutoReply,
      replyContactAlias: firstOf('contact'),
      useCustomAutoReply,
      customAutoReply: quoted ? quoted[1] : '',
      executionMode,
      scheduledTime,
    },
    users,
    notes,
  );
}

/** Extracts offboarding fields with Gemini structured output (lazy-loads @google/genai). */
export async function extractOffboardFieldsWithGemini(
  apiKey: string,
  text: string,
  users: EntraUser[],
  now: Date = new Date(),
): Promise<QuickFillResult> {
  const { GoogleGenAI, Type } = await import('@google/genai');
  const ai = new GoogleGenAI({ apiKey });
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), GEMINI_TIMEOUT_MS);
  const directory = users.map((u) => `${u.alias} | ${u.displayName} | ${u.mail} | ${u.jobTitle} | ${u.department}`).join('\n');
  try {
    const response = await ai.models.generateContent({
      model: KEITH_QUICKFILL_MODEL,
      contents:
        `Current local date/time (US Eastern): ${toLocalInputValue(now)}\n\n` +
        `KEITH directory (alias | name | email | title | department):\n${directory}\n\n` +
        `Ticket / SAR form text:\n"""\n${text}\n"""`,
      config: {
        abortSignal: controller.signal,
        temperature: 0,
        systemInstruction:
          'You extract employee-offboarding instructions for KEITH IT from raw ticket, email, or SAR form text. ' +
          'Return ONLY aliases that exist in the provided directory; never invent people. ' +
          'Use empty strings, empty arrays, or false when the text does not specify a value. ' +
          'action is "DeleteMailbox" only when the text explicitly asks to delete/remove the mailbox; otherwise "ConvertToShared". ' +
          'Set useCustomAutoReply true only when the text supplies the exact message wording, and put that wording in customAutoReply. ' +
          'executionMode is "Scheduled" only when a specific future date/time is requested; scheduledTime must then be "YYYY-MM-DDTHH:mm" in US Eastern local time.',
        responseMimeType: 'application/json',
        responseSchema: {
          type: Type.OBJECT,
          properties: {
            employeeAlias: { type: Type.STRING, description: 'Directory alias of the employee being offboarded.' },
            action: { type: Type.STRING, enum: ['ConvertToShared', 'DeleteMailbox'] },
            delegateAliases: {
              type: Type.ARRAY,
              items: { type: Type.STRING },
              description: 'Directory aliases to receive Full Access & Send As on the mailbox.',
            },
            forwardToAlias: { type: Type.STRING, description: 'Directory alias to forward incoming email to.' },
            setAutoReply: { type: Type.BOOLEAN },
            replyContactAlias: { type: Type.STRING, description: 'Directory alias listed as the contact in the auto-reply.' },
            useCustomAutoReply: { type: Type.BOOLEAN },
            customAutoReply: { type: Type.STRING },
            executionMode: { type: Type.STRING, enum: ['Immediate', 'Scheduled'] },
            scheduledTime: { type: Type.STRING, description: 'YYYY-MM-DDTHH:mm (US Eastern) or empty.' },
          },
          required: [
            'employeeAlias',
            'action',
            'delegateAliases',
            'forwardToAlias',
            'setAutoReply',
            'replyContactAlias',
            'useCustomAutoReply',
            'customAutoReply',
            'executionMode',
            'scheduledTime',
          ],
        },
      },
    });
    const body = response.text;
    if (!body) throw new Error('Gemini returned an empty response.');
    return normalizeQuickFill(JSON.parse(body), users);
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Reads the module's Vite env vars without crashing in non-Vite hosts.
 * Each key is referenced literally (`import.meta.env.VITE_X`) so a Vite build
 * inlines ONLY these two values — never the whole env object.
 */
function readViteEnv(): { geminiKey: string; webhookUrl: string } {
  let geminiKey = '';
  let webhookUrl = '';
  try {
    geminiKey = String(import.meta.env.VITE_GEMINI_API_KEY ?? '').trim();
  } catch {
    /* non-Vite host */
  }
  try {
    webhookUrl = String(import.meta.env.VITE_OFFBOARD_WEBHOOK_URL ?? '').trim();
  } catch {
    /* non-Vite host */
  }
  return { geminiKey, webhookUrl };
}

/** Azure Automation webhooks don't send CORS headers, so the browser must go through the same-origin proxy. */
const AZURE_AUTOMATION_WEBHOOK_RE = /^https?:\/\/[^/?#]*\.azure-automation\.net(?:[/?#]|$)/i;

/**
 * Resolves where the browser POSTs the offboarding JSON:
 * `webhookUrl` prop → VITE_OFFBOARD_WEBHOOK_URL → '/api/offboard'.
 * Azure Automation webhook URLs are always routed through the same-origin
 * `/api/offboard` proxy (no browser CORS support, and the URL carries a secret token).
 */
export function resolveOffboardWebhookUrl(propUrl?: string, envUrl?: string): string {
  const configured = (propUrl ?? '').trim() || (envUrl ?? '').trim();
  if (!configured || AZURE_AUTOMATION_WEBHOOK_RE.test(configured)) return KEITH_DEFAULT_WEBHOOK_PATH;
  return configured;
}

/** The Azure Automation webhook URL (prop first, then env) used for the no-proxy fallback, if any. */
export function resolveDirectAzureWebhookUrl(propUrl?: string, envUrl?: string): string | undefined {
  return [propUrl, envUrl].map((u) => (u ?? '').trim()).find((u) => AZURE_AUTOMATION_WEBHOOK_RE.test(u));
}

/** Hides query strings (webhook tokens) when showing a URL in the UI or audit log. */
export function redactWebhookUrl(url: string): string {
  const q = url.search(/[?#]/);
  return q === -1 ? url : `${url.slice(0, q)}?…`;
}

/* ========================================================================== */
/*  M4 — Execution engine, jobs queue, audit note                             */
/* ========================================================================== */

/** Target OU for disabled on-prem accounts. */
export const KEITH_DISABLED_OU = 'OU=Disabled Users,DC=kaai,DC=local';

/** Always receive the offboarding receipt / CC (plus the submitter). */
export const KEITH_RECEIPT_RECIPIENTS: readonly string[] = [
  'IT@keithteam.com',
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'nconnors@keithteam.com',
  'rmagee@keithteam.com',
  'jwerthaiser@keithteam.com',
];

/** localStorage key for the Scheduled & Recent Jobs queue. */
export const KEITH_JOBS_STORAGE_KEY = 'keith_offboard_jobs';
/** localStorage key persisting an active Live offboarding job across page refreshes. */
export const KEITH_ACTIVE_LIVE_OFFBOARD_KEY = 'keith_active_offboard_job_v1';

/** Default webhook path when VITE_OFFBOARD_WEBHOOK_URL / `webhookUrl` prop are not set. */
export const KEITH_DEFAULT_WEBHOOK_PATH = '/api/offboard';
export const KEITH_JOB_STATUS_PROXY_URL = '/api/job-status';
export const KEITH_JOB_STATUS_DIRECT_URL = 'https://keith-dc01:8765/api/job-status';

const DRY_RUN_STEP_MS = 250;
const DRY_RUN_PENDING_MS = 150;
const LIVE_POLL_INTERVAL_MS = 3_000;
const WEBHOOK_TIMEOUT_MS = 30_000;
const MAX_HISTORY_JOBS = 50;

export type ExecStepStatus = 'pending' | 'running' | 'success' | 'warning' | 'skipped' | 'queued' | 'error';

export interface ExecStep {
  /** 1-based step number (1–9). */
  n: number;
  title: string;
  /** What the step does (shown while pending/running). */
  description: string;
  status: ExecStepStatus;
  /** Outcome text (shown once finished). */
  result: string;
  /** ISO timestamp of the last status change. */
  at?: string;
}

export interface ExecutionRun {
  id: string;
  jobId: string;
  source: 'form' | 'queue';
  runMode: OffboardRunMode;
  body: OffboardWebhookBody;
  employeeIsDirSynced: boolean;
  steps: ExecStep[];
  phase: 'running' | 'done' | 'failed';
  startedAt: string;
  finishedAt?: string;
  live?: {
    url: string;
    state: 'sending' | 'accepted' | 'error';
    httpStatus?: number;
    message: string;
    responseSnippet?: string;
    remoteJobId?: string;
    lines?: string[];
    updatedAt?: string;
  };
}

/** Queue status lifecycle. */
export type KeithJobStatus =
  | 'Scheduled (Local Dry-Run)' // Dry-Run schedule kept in this browser
  | 'Sending to Keith-DC01' //    Live schedule POST in flight
  | 'Scheduled on Keith-DC01' //  Keith-DC01 registered a Windows Scheduled Task
  | 'Schedule Failed' //          Live schedule POST failed (Retry available)
  | 'Cancelling on Keith-DC01' // CancelScheduled POST in flight
  | 'Cancelled on Keith-DC01' //  Keith-DC01 unregistered the Windows Scheduled Task
  | 'Running'
  | 'Completed'
  | 'Failed';

/** Statuses that represent a not-yet-executed scheduled offboarding (kept out of "history"). */
export const KEITH_PENDING_JOB_STATUSES: readonly KeithJobStatus[] = [
  'Scheduled (Local Dry-Run)',
  'Sending to Keith-DC01',
  'Scheduled on Keith-DC01',
  'Schedule Failed',
  'Cancelling on Keith-DC01',
];
const isPendingJob = (j: { status: KeithJobStatus }) => KEITH_PENDING_JOB_STATUSES.includes(j.status);

/**
 * Every `action` value Keith-DC01's webhook understands. The form payload only ever
 * uses the two mailbox actions; 'CancelScheduled' is sent by OffboardCancelRequest.
 */
export type OffboardAction = OffboardPayload['action'] | 'CancelScheduled';

/** Body POSTed to the webhook to cancel (unregister) a Keith-DC01 Windows Scheduled Task. */
export interface OffboardCancelRequest {
  employeeAlias: string;
  employeeDisplayName: string;
  action: Extract<OffboardAction, 'CancelScheduled'>;
  scheduledTime: string;
  submittedBy: string;
}

/** Persisted entry in the Scheduled & Recent Jobs queue. */
export interface KeithOffboardJob {
  id: string;
  createdAt: string;
  status: KeithJobStatus;
  runMode: OffboardRunMode;
  employeeIsDirSynced: boolean;
  body: OffboardWebhookBody;
  completedAt?: string;
  resultSummary?: string;
  /** Last failed "Cancel on Keith-DC01" attempt (job stays Scheduled on Keith-DC01). */
  cancelError?: string;
}

export function m365BackupLine(action: OffboardPayload['action']): string {
  return action === 'ConvertToShared'
    ? 'RETAINED — No removal needed for Shared Mailbox'
    : 'REMOVE — Flagged for M365 backup removal';
}

/** Fixed receipt recipients plus the submitter, de-duplicated case-insensitively. */
export function getReceiptRecipients(submittedBy: string): string[] {
  const seen = new Set<string>();
  return [...KEITH_RECEIPT_RECIPIENTS, submittedBy]
    .map((e) => e.trim())
    .filter((e) => {
      const k = e.toLowerCase();
      if (!e || seen.has(k)) return false;
      seen.add(k);
      return true;
    });
}

export interface ExecutionPlanStep {
  n: number;
  title: string;
  description: string;
  outcome: 'success' | 'skipped';
  result: string;
}

/** Builds the 9-stage offboarding plan (and expected dry-run outcome) for a payload. */
export function buildExecutionPlan(body: OffboardWebhookBody, employeeIsDirSynced: boolean): ExecutionPlanStep[] {
  const a = body.employeeAlias;
  const shared = body.action === 'ConvertToShared';
  const handover: string[] = [];
  if (body.delegateAliases.length) handover.push(`FullAccess + SendAs → ${body.delegateAliases.join(', ')}`);
  if (body.forwardToAlias) handover.push(`Forwarding → ${body.forwardToAlias}`);
  if (body.setAutoReply && body.autoReplyHtmlPreview) {
    handover.push(
      `verified HTML Auto-Reply enabled (${body.useCustomAutoReply ? 'Custom Message' : 'Standard KEITH Transition Template'})`,
    );
  }
  const recipients = getReceiptRecipients(body.submittedBy);

  return [
    {
      n: 1,
      title: 'On-Prem AD (Keith-DC01)',
      description: `Disable user, move to ${KEITH_DISABLED_OU}, remove from "DUO Users" SG.`,
      outcome: employeeIsDirSynced ? 'success' : 'skipped',
      result: employeeIsDirSynced
        ? `Disabled ${a}; moved to ${KEITH_DISABLED_OU}; removed from "DUO Users" security group.`
        : 'Email-Only (cloud) account — no on-prem AD object to disable.',
    },
    {
      n: 2,
      title: 'Hybrid Sync Disconnect',
      description: 'Run 2× Delta AD Syncs (Start-ADSyncSyncCycle -PolicyType Delta).',
      outcome: employeeIsDirSynced ? 'success' : 'skipped',
      result: employeeIsDirSynced
        ? 'Ran 2× Start-ADSyncSyncCycle -PolicyType Delta.'
        : 'Email-Only (cloud) account — no AD sync required.',
    },
    {
      n: 3,
      title: 'Cloud Account & Mailbox',
      description: shared
        ? 'Restore cloud object & convert to Shared Mailbox.'
        : 'Delete cloud account and mailbox.',
      outcome: 'success',
      result: shared
        ? `${employeeIsDirSynced ? 'Restored cloud object from Entra deleted items; c' : 'C'}onverted ${a} to a Shared Mailbox (Set-Mailbox -Type Shared).`
        : `Deleted cloud account ${a} (mailbox enters soft-delete retention).`,
    },
    {
      n: 4,
      title: 'M365 Sign-In Block & Device Sign-Out',
      description:
        'Block M365 sign-in in Admin Center (accountEnabled = false), sign out of all O365 sessions/refresh tokens across all devices (Revoke-MgUserSignInSession), and remove mobile device partnerships.',
      outcome: 'success',
      result:
        'Block M365 sign-in in Admin Center (accountEnabled = false), sign out of all O365 sessions/refresh tokens across all devices (Revoke-MgUserSignInSession), and remove mobile device partnerships.',
    },
    {
      n: 5,
      title: 'Microsoft Teams',
      description: 'Remove CsPhoneNumberAssignment & clear voice routing policy.',
      outcome: 'success',
      result: 'Removed CsPhoneNumberAssignment; cleared voice routing policy.',
    },
    {
      n: 6,
      title: 'Group & Shared Mailbox Cleanup',
      description: 'Remove from DLs, M365 Groups (skipping Dynamic groups), and other Shared Mailboxes.',
      outcome: 'success',
      result: 'Removed from distribution lists, M365 Groups (Dynamic groups skipped), and other Shared Mailbox permissions.',
    },
    {
      n: 7,
      title: 'Handover & Auto-Reply',
      description: 'Apply FullAccess/SendAs delegates, forwarding, and verified HTML Auto-Reply.',
      outcome: !shared || handover.length === 0 ? 'skipped' : 'success',
      result: !shared
        ? 'Mailbox is being deleted — handover not applicable.'
        : handover.length === 0
          ? 'No delegates, forwarding, or auto-reply requested.'
          : `Applied ${handover.join('; ')}.`,
    },
    {
      n: 8,
      title: 'Directory & Licensing',
      description: 'Hide from GAL, set Office to "Disabled", and unassign all M365 licenses.',
      outcome: 'success',
      result: 'Hidden from GAL; Office set to "Disabled"; unassigned all M365 licenses.',
    },
    {
      n: 9,
      title: 'M365 Backup & Receipt',
      description: 'Log M365 Backup status and email the receipt.',
      outcome: 'success',
      result: `M365 Backup: ${m365BackupLine(body.action)}. Receipt emailed to ${recipients.join(', ')}.`,
    },
  ];
}

/** Converts the auto-reply HTML produced by buildKeithAutoReplyHtml back to plain text. */
export function htmlToPlainText(html: string): string {
  return html
    .replace(/<br\s*\/?>\n?/gi, '\n')
    .replace(/<[^>]+>/g, '')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&amp;/g, '&')
    .trim();
}

const fmtClock = (iso?: string) =>
  iso ? new Date(iso).toLocaleTimeString('en-US', { hour12: false, hour: '2-digit', minute: '2-digit', second: '2-digit' }) : '--:--:--';

const STEP_TAG: Record<ExecStepStatus, string> = {
  success: '[OK]',
  warning: '[WARN]',
  skipped: '[SKIPPED]',
  queued: '[QUEUED]',
  error: '[ERROR]',
  pending: '[NOT RUN]',
  running: '[RUNNING]',
};

/** Timestamped plain-text summary for pasting into the ticket's time entry. */
export function buildTimeEntryNote(run: ExecutionRun, usersByAlias?: Map<string, EntraUser>): string {
  const b = run.body;
  const shared = b.action === 'ConvertToShared';
  const nm = (a: string) => {
    const u = usersByAlias?.get(a);
    return u ? `${u.displayName} (${a})` : a;
  };
  const ended = run.finishedAt ?? new Date().toISOString();
  const seconds = ((Date.parse(ended) - Date.parse(run.startedAt)) / 1000).toFixed(1);
  const timing =
    b.executionMode === 'Scheduled' && b.scheduledTime
      ? `Scheduled for ${formatScheduled(b.scheduledTime)}${run.source === 'queue' ? ' (started via Run Now)' : ''}`
      : 'Immediate';
  const mode =
    run.runMode === 'DryRun'
      ? 'DRY-RUN SIMULATION — no changes were made'
      : `LIVE — Keith-DC01 webhook (${redactWebhookUrl(run.live?.url ?? '')})${run.live?.httpStatus ? ` HTTP ${run.live.httpStatus}` : ''}${
          run.live?.state === 'error' ? ` — FAILED: ${run.live.message}` : ''
        }`;
  const result = run.phase === 'done' ? (run.steps.some((s) => s.status === 'queued') ? 'Accepted / queued on Keith-DC01' : 'Completed') : run.phase === 'failed' ? 'FAILED' : 'In progress';

  let autoReply: string[];
  if (!shared) autoReply = ['Auto-Reply: N/A — mailbox deleted'];
  else if (!b.setAutoReply || !b.autoReplyHtmlPreview) autoReply = ['Auto-Reply: OFF'];
  else {
    autoReply = [
      `Auto-Reply: ON — ${b.useCustomAutoReply ? 'Custom Message' : 'Standard KEITH Transition Template'}${
        b.replyContactAlias ? ` (contact ${nm(b.replyContactAlias)})` : ''
      }`,
      '--- Auto-Reply Text ---',
      htmlToPlainText(b.autoReplyHtmlPreview),
      '--- End Auto-Reply ---',
    ];
  }
  const receiptVerb = run.runMode === 'DryRun' ? 'Receipt (simulated) to' : 'Receipt emailed by Keith-DC01 to';

  return [
    'KEITH Employee Offboarding — Ticket Time-Entry Note',
    `Date: ${new Date(ended).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'medium' })} (duration ${seconds}s)`,
    `Mode: ${mode}`,
    `Result: ${result}`,
    `Employee: ${b.employeeDisplayName} (${b.employeeAlias})`,
    `Submitted by: ${b.submittedBy}`,
    `Timing: ${timing}`,
    `Mailbox action: ${shared ? 'Convert to Shared Mailbox' : 'Delete Mailbox'}`,
    `M365 Backup: ${m365BackupLine(b.action)}`,
    `Delegates (FullAccess/SendAs): ${b.delegateAliases.length ? b.delegateAliases.map(nm).join(', ') : 'None'}`,
    `Forwarding: ${b.forwardToAlias ? nm(b.forwardToAlias) : 'None'}`,
    '',
    'Execution log:',
    ...run.steps.map((s) => `[${fmtClock(s.at)}] ${STEP_TAG[s.status]} ${s.n}. ${s.title} — ${s.result || s.description}`),
    '',
    ...autoReply,
    '',
    `${receiptVerb}: ${getReceiptRecipients(b.submittedBy).join(', ')}`,
  ].join('\n');
}

const newId = () =>
  typeof crypto !== 'undefined' && 'randomUUID' in crypto
    ? crypto.randomUUID()
    : `job-${Date.now().toString(36)}-${Math.random().toString(36).slice(2, 8)}`;

const sleep = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));

/**
 * Loads the persisted queue and repairs states left behind by a closed dialog or
 * an older version of this module:
 *  - "Running" → Failed (interrupted)
 *  - "Sending to Keith-DC01" → Schedule Failed (outcome unknown — verify on DC01)
 *  - legacy "Scheduled" (M4) → "Scheduled (Local Dry-Run)" for Dry-Run jobs, or
 *    "Schedule Failed" for Live jobs (they were never registered on Keith-DC01).
 */
function loadJobs(): KeithOffboardJob[] {
  try {
    const raw = localStorage.getItem(KEITH_JOBS_STORAGE_KEY);
    const arr: unknown = raw ? JSON.parse(raw) : [];
    if (!Array.isArray(arr)) return [];
    return arr
      .filter(
        (j): j is KeithOffboardJob =>
          !!j && typeof j === 'object' && typeof (j as KeithOffboardJob).id === 'string' &&
          !!(j as KeithOffboardJob).body && typeof (j as KeithOffboardJob).body.employeeAlias === 'string',
      )
      .map((j): KeithOffboardJob => {
        const status = j.status as string;
        if (status === 'Running') {
          return { ...j, status: 'Failed', resultSummary: 'Interrupted — the dialog closed during execution. Verify on Keith-DC01.' };
        }
        if (status === 'Sending to Keith-DC01') {
          return { ...j, status: 'Schedule Failed', resultSummary: 'Interrupted while sending — check Keith-DC01 (Get-ScheduledTask) before retrying.' };
        }
        if (status === 'Cancelling on Keith-DC01') {
          return { ...j, status: 'Scheduled on Keith-DC01', cancelError: 'Cancel was interrupted — check Keith-DC01 (Get-ScheduledTask) before retrying.' };
        }
        if (status === 'Scheduled') {
          return j.runMode === 'LiveWebhook'
            ? { ...j, status: 'Schedule Failed', resultSummary: 'Saved before server-side scheduling — not registered on Keith-DC01. Click Retry to register it.' }
            : { ...j, status: 'Scheduled (Local Dry-Run)' };
        }
        return j;
      });
  } catch {
    return [];
  }
}

/** Persists the queue: every pending scheduled job plus the most recent history entries. */
function saveJobs(jobs: KeithOffboardJob[]) {
  try {
    let history = 0;
    const kept = jobs.filter((j) => isPendingJob(j) || history++ < MAX_HISTORY_JOBS);
    localStorage.setItem(KEITH_JOBS_STORAGE_KEY, JSON.stringify(kept));
  } catch {
    /* storage unavailable (private mode / quota) — queue stays in memory */
  }
}

/** One-line description of a failed webhook response (prefers the server's `error`/`message`). */
function describeWebhookFailure(res: { status: number; statusText: string; text: string; json: unknown }): string {
  const j = (res.json && typeof res.json === 'object' ? res.json : {}) as Record<string, unknown>;
  const detail =
    (typeof j.error === 'string' && j.error) || (typeof j.message === 'string' && j.message) || res.text.slice(0, 160);
  return `HTTP ${res.status}${res.statusText ? ` ${res.statusText}` : ''}${detail ? ` — ${detail}` : ''}`;
}

export interface WebhookPostResult {
  ok: boolean;
  status: number;
  statusText: string;
  text: string;
  json: unknown;
  /**
   * True when the same-origin proxy was missing and the body was dispatched directly to
   * Azure Automation with `mode: 'no-cors'`. The response is opaque: the browser cannot
   * read the status, so success means "dispatched", not "confirmed by Keith-DC01".
   */
  directDispatch?: boolean;
}

/**
 * The same-origin proxy is "missing" when /api/offboard returns 404/405 (e.g. inside
 * Google AI Studio, where vite.config.ts isn't running) or a host SPA fallback answers
 * with an HTML page instead of the webhook's JSON.
 */
function isMissingProxyResponse(url: string, status: number, contentType: string): boolean {
  if (url !== KEITH_DEFAULT_WEBHOOK_PATH) return false;
  return status === 404 || status === 405 || /text\/html/i.test(contentType);
}

/**
 * POSTs a JSON body (offboarding payload or cancel request) to Keith-DC01 with a timeout.
 *
 * Fallback (Google AI Studio / no Vite proxy): if `/api/offboard` is missing and an Azure
 * Automation webhook URL is available (`webhookUrl` prop or VITE_OFFBOARD_WEBHOOK_URL), POST
 * straight to Azure with `mode: 'no-cors'` + `text/plain` (a CORS "simple request") and treat
 * the opaque response as successfully dispatched.
 */
async function postOffboardWebhook(
  url: string,
  body: OffboardWebhookBody | OffboardCancelRequest,
  directAzureUrl?: string,
): Promise<WebhookPostResult> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), WEBHOOK_TIMEOUT_MS);
  const json = JSON.stringify(body);
  try {
    const res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
      body: json,
      signal: controller.signal,
    });
    const contentType = res.headers.get('content-type') ?? '';
    const text = await res.text();

    if (isMissingProxyResponse(url, res.status, contentType)) {
      if (!isSameOriginHttpsPortal()) {
        try {
          const dc01Res = await fetch('https://keith-dc01:8765/api/offboard', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
            body: json,
            signal: controller.signal,
          });
          const dc01Text = await dc01Res.text();
          let dc01Parsed: unknown = null;
          try {
            dc01Parsed = dc01Text ? JSON.parse(dc01Text) : null;
          } catch {
            dc01Parsed = null;
          }
          return {
            ok: dc01Res.ok,
            status: dc01Res.status,
            statusText: dc01Res.statusText,
            text: dc01Text,
            json: dc01Parsed,
          };
        } catch {
          /* fall through to directAzureUrl if Keith-DC01:8765 is not directly reachable */
        }
      }
      if (directAzureUrl) {
        const direct = await fetch(directAzureUrl, {
          method: 'POST',
          mode: 'no-cors',
          headers: { 'Content-Type': 'text/plain;charset=UTF-8' },
          body: json,
          signal: controller.signal,
        });
        if (direct.type === 'opaque' || direct.ok) {
          return { ok: true, status: direct.status, statusText: '', text: '', json: null, directDispatch: true };
        }
        return { ok: false, status: direct.status, statusText: direct.statusText, text: '', json: null, directDispatch: true };
      }
      return {
        ok: false,
        status: res.status,
        statusText: res.statusText,
        text: '',
        json: {
          error:
            'No /api/offboard proxy is available on this host. Provide an Azure Automation webhook URL via the webhookUrl prop or VITE_OFFBOARD_WEBHOOK_URL.',
        },
      };
    }

    let parsed: unknown = null;
    try {
      parsed = text ? JSON.parse(text) : null;
    } catch {
      parsed = null;
    }
    return { ok: res.ok, status: res.status, statusText: res.statusText, text, json: parsed };
  } finally {
    clearTimeout(timer);
  }
}

/** Short human label for the HTTP outcome of a successful POST. */
const httpOutcome = (res: WebhookPostResult) =>
  res.directDispatch ? 'direct Azure Automation dispatch' : `HTTP ${res.status}`;

/**
 * Maps an optional Keith-DC01 response onto the tracker. Expected (optional) shape:
 *   { "steps": [ { "step": 1-9, "status": "success|skipped|error|queued", "message": "..." } ] }
 * Without per-step results, every step is shown as QUEUED (handed off to Keith-DC01).
 */
function mapWebhookSteps(steps: ExecStep[], plan: ExecutionPlanStep[], json: unknown, at: string): ExecStep[] {
  const arr =
    json && typeof json === 'object' && Array.isArray((json as { steps?: unknown }).steps)
      ? ((json as { steps: unknown[] }).steps)
      : null;
  if (!arr) return steps.map((s) => ({ ...s, status: 'queued', result: 'Handed off to Keith-DC01 for execution.', at }));
  return steps.map((s, i) => {
    const entry = arr.find((x) => !!x && typeof x === 'object' && Number((x as { step?: unknown }).step) === s.n) ?? arr[i];
    const rec = (entry && typeof entry === 'object' ? entry : {}) as Record<string, unknown>;
    const st = String(rec.status ?? '').toLowerCase();
    const status: ExecStepStatus = /^(success|succeeded|ok|done|completed)$/.test(st)
      ? 'success'
      : /^(warn|warning)$/.test(st)
        ? 'warning'
        : /^skip/.test(st)
          ? 'skipped'
          : /^(error|fail|failed)$/.test(st)
            ? 'error'
            : 'queued';
    const fallback =
      status === 'success'
        ? plan[i].result
        : status === 'warning'
          ? 'Completed with warnings on Keith-DC01.'
          : status === 'skipped'
            ? plan[i].outcome === 'skipped' ? plan[i].result : 'Skipped by Keith-DC01.'
            : status === 'error'
              ? 'Step failed on Keith-DC01.'
              : 'Queued on Keith-DC01.';
    const message = typeof rec.message === 'string' && rec.message.trim() ? rec.message.trim() : fallback;
    return { ...s, status, result: message, at };
  });
}

export type OffboardLiveStepStatus = 'pending' | 'running' | 'completed' | 'warning' | 'skipped' | 'failed';
export type OffboardLiveJobState = 'Running' | 'Completed' | 'CompletedWithWarnings' | 'Failed';

export interface OffboardLiveStep {
  n: number;
  key: string;
  label: string;
  status: OffboardLiveStepStatus;
  detail: string;
}

export const DEFAULT_OFFBOARD_LIVE_STEPS: readonly OffboardLiveStep[] = [
  { n: 1, key: 'guardrail_auth', label: 'Guardrails & Pre-Flight Auth', status: 'running', detail: 'Initializing KEITH-DC01 offboarding worker…' },
  { n: 2, key: 'ad_disable', label: 'AD Disable, DUO & Token Revoke', status: 'pending', detail: 'Queued' },
  { n: 3, key: 'entra_sync', label: 'ADSync Watch & Cloud Restore', status: 'pending', detail: 'Queued' },
  { n: 4, key: 'mailbox_action', label: 'Shared Mailbox / Action', status: 'pending', detail: 'Queued' },
  { n: 5, key: 'sessions_security', label: 'Block Sign-In & Mobile Wipe', status: 'pending', detail: 'Queued' },
  { n: 6, key: 'teams_phone', label: 'Teams Phone & Voice Policy', status: 'pending', detail: 'Queued' },
  { n: 7, key: 'groups_cleanup', label: 'Security, M365 Groups & DLs', status: 'pending', detail: 'Queued' },
  { n: 8, key: 'mail_routing', label: 'Auto-Reply, Forwarding & Delegates', status: 'pending', detail: 'Queued' },
  { n: 9, key: 'it_data_hub', label: 'IT Data Hub (Firebase) Move & Verify', status: 'pending', detail: 'Queued' },
  { n: 10, key: 'licenses_dq', label: 'GAL Hide, Licenses & DQ/IT Emails', status: 'pending', detail: 'Queued' },
];

/** Exact JSON shape returned by `GET /api/job-status?jobId=<jobId>` on Keith-DC01. */
export interface KeithDc01JobStatusResponse {
  jobId: string;
  employeeAlias?: string;
  employeeDisplayName?: string;
  employeeEmail?: string;
  action?: string;
  status: 'queued' | 'running' | 'completed' | 'failed';
  state?: OffboardLiveJobState;
  currentStage?: string;
  startedAt?: string;
  updatedAt?: string;
  completedAt?: string | null;
  dqEmailSent?: boolean;
  dqTicketText?: string;
  steps?: OffboardLiveStep[];
  lines?: string[];
  error?: string | null;
}

export interface PersistedLiveOffboardJob {
  remoteJobId: string;
  localJobId: string;
  employeeAlias: string;
  employeeDisplayName: string;
  employeeEmail: string;
  action: OffboardPayload['action'];
  startedAt: string;
  state: OffboardLiveJobState;
  currentStage: string;
  updatedAt: string;
  completedAt?: string | null;
  dqEmailSent?: boolean;
  dqTicketText?: string;
  error?: string | null;
  steps: OffboardLiveStep[];
  lines: string[];
}

function loadPersistedLiveOffboardJob(): PersistedLiveOffboardJob | null {
  try {
    const raw = window.localStorage.getItem(KEITH_ACTIVE_LIVE_OFFBOARD_KEY);
    if (!raw) return null;
    const parsed = JSON.parse(raw) as Partial<PersistedLiveOffboardJob>;
    if (!parsed || typeof parsed !== 'object' || !parsed.remoteJobId) return null;
    // Never resurrect terminal (Completed/Failed) or stale (>60m) jobs from localStorage
    const isTerminal =
      parsed.state === 'Completed' ||
      parsed.state === 'CompletedWithWarnings' ||
      parsed.state === 'Failed';
    const startedMs = parsed.startedAt ? Date.parse(String(parsed.startedAt)) : NaN;
    const isStale = !Number.isNaN(startedMs) && Date.now() - startedMs > 60 * 60 * 1000;
    if (isTerminal || isStale) {
      window.localStorage.removeItem(KEITH_ACTIVE_LIVE_OFFBOARD_KEY);
      return null;
    }
    return {
      remoteJobId: String(parsed.remoteJobId),
      localJobId: String(parsed.localJobId || parsed.remoteJobId),
      employeeAlias: String(parsed.employeeAlias || ''),
      employeeDisplayName: String(parsed.employeeDisplayName || parsed.employeeAlias || 'Employee'),
      employeeEmail: String(parsed.employeeEmail || ''),
      action: parsed.action === 'DeleteMailbox' ? 'DeleteMailbox' : 'ConvertToShared',
      startedAt: String(parsed.startedAt || new Date().toISOString()),
      state:
        parsed.state === 'Completed' ||
        parsed.state === 'CompletedWithWarnings' ||
        parsed.state === 'Failed'
          ? parsed.state
          : 'Running',
      currentStage: String(parsed.currentStage || 'Polling KEITH-DC01…'),
      updatedAt: String(parsed.updatedAt || new Date().toISOString()),
      completedAt: parsed.completedAt ?? null,
      dqEmailSent: Boolean(parsed.dqEmailSent),
      dqTicketText: typeof parsed.dqTicketText === 'string' ? parsed.dqTicketText : '',
      error: typeof parsed.error === 'string' ? parsed.error : null,
      steps:
        Array.isArray(parsed.steps) && parsed.steps.length === DEFAULT_OFFBOARD_LIVE_STEPS.length
          ? parsed.steps
          : DEFAULT_OFFBOARD_LIVE_STEPS.map((s) => ({ ...s })),
      lines: Array.isArray(parsed.lines) ? parsed.lines.map(String) : [],
    };
  } catch {
    return null;
  }
}

function savePersistedLiveOffboardJob(job: PersistedLiveOffboardJob | null) {
  try {
    if (!job || job.state !== 'Running') {
      window.localStorage.removeItem(KEITH_ACTIVE_LIVE_OFFBOARD_KEY);
    } else {
      window.localStorage.setItem(KEITH_ACTIVE_LIVE_OFFBOARD_KEY, JSON.stringify(job));
    }
  } catch {
    /* storage quota / disabled */
  }
}

function normalizeLiveStepStatus(raw: unknown): OffboardLiveStepStatus {
  const s = String(raw ?? '').trim().toLowerCase();
  if (s === 'completed' || s === 'success' || s === 'ok' || s === 'done') return 'completed';
  if (s === 'warning' || s === 'warn') return 'warning';
  if (s === 'skipped' || s === 'skip') return 'skipped';
  if (s === 'failed' || s === 'error' || s === 'fatal') return 'failed';
  if (s === 'running' || s === 'in_progress') return 'running';
  return 'pending';
}

/**
 * Merges Keith-DC01 job-status payload into 9 live stage cards.
 * Uses structured `steps` when present, and ALWAYS parses deterministic
 * `[HH:mm:ss] [Stage N/9] [RUNNING|COMPLETED|WARNING|SKIPPED|FAILED] <detail>` lines
 * so all 9 cards update live even when only `{ jobId, status, lines, error }` is returned.
 */
export function buildLiveOffboardSteps(
  jobStatus: KeithDc01JobStatusResponse,
  prevSteps?: OffboardLiveStep[],
): { steps: OffboardLiveStep[]; state: OffboardLiveJobState; currentStage: string; activeStageNum: number } {
  const steps: OffboardLiveStep[] = DEFAULT_OFFBOARD_LIVE_STEPS.map((d, i) => {
    const prev = prevSteps?.[i];
    return {
      n: d.n,
      key: d.key,
      label: d.label,
      status: prev ? prev.status : 'pending',
      detail: prev ? prev.detail : 'Queued',
    };
  });

  if (Array.isArray(jobStatus.steps) && jobStatus.steps.length > 0) {
    for (const raw of jobStatus.steps) {
      const idx =
        typeof raw.n === 'number' && raw.n >= 1 && raw.n <= DEFAULT_OFFBOARD_LIVE_STEPS.length
          ? raw.n - 1
          : steps.findIndex((s) => s.key === raw.key);
      if (idx >= 0 && idx < DEFAULT_OFFBOARD_LIVE_STEPS.length) {
        steps[idx] = {
          ...steps[idx],
          label: raw.label || steps[idx].label,
          status: normalizeLiveStepStatus(raw.status),
          detail: typeof raw.detail === 'string' && raw.detail.trim() ? raw.detail.trim() : steps[idx].detail,
        };
      }
    }
  } else if (Array.isArray(jobStatus.lines) && jobStatus.lines.length > 0) {
    // Parse deterministic lines: [HH:mm:ss] [Stage N/9] [STATUS] Detail
    let highestTouched = 1;
    const stageRegex = /\[Stage\s+(10|[1-9])\/(?:9|10)\]\s*\[(RUNNING|COMPLETED|WARNING|SKIPPED|FAILED)\]\s*(.+)$/i;
    for (const rawLine of jobStatus.lines) {
      const m = stageRegex.exec(rawLine.trim());
      if (!m) continue;
      const stageNum = Number(m[1]);
      const st = normalizeLiveStepStatus(m[2]);
      const det = m[3].trim();
      if (stageNum >= 1 && stageNum <= DEFAULT_OFFBOARD_LIVE_STEPS.length) {
        highestTouched = Math.max(highestTouched, stageNum);
        steps[stageNum - 1] = {
          ...steps[stageNum - 1],
          status: st,
          detail: det || steps[stageNum - 1].detail,
        };
      }
    }
    if (jobStatus.status === 'failed' && !steps.some((s) => s.status === 'failed')) {
      steps[highestTouched - 1].status = 'failed';
      if (jobStatus.error) steps[highestTouched - 1].detail = jobStatus.error;
    }
  }

  const hasFailed = jobStatus.status === 'failed' || steps.some((s) => s.status === 'failed');
  const hasWarn = steps.some((s) => s.status === 'warning');
  const state: OffboardLiveJobState =
    jobStatus.state === 'Failed' || hasFailed
      ? 'Failed'
      : jobStatus.state === 'CompletedWithWarnings'
        ? 'CompletedWithWarnings'
        : jobStatus.state === 'Completed'
          ? 'Completed'
          : jobStatus.status === 'completed'
            ? hasWarn
              ? 'CompletedWithWarnings'
              : 'Completed'
            : 'Running';

  const runningStep = steps.find((s) => s.status === 'running');
  const failedStep = steps.find((s) => s.status === 'failed');
  const lastDoneStep = [...steps].reverse().find((s) => s.status !== 'pending');
  const activeStep = runningStep ?? failedStep ?? lastDoneStep ?? steps[0];

  const currentStage =
    (typeof jobStatus.currentStage === 'string' && jobStatus.currentStage.trim()) ||
    (state === 'Completed'
      ? 'All 10 offboarding stages completed.'
      : state === 'CompletedWithWarnings'
        ? 'Completed with warnings — review stage details below.'
        : state === 'Failed'
          ? jobStatus.error || `Failed at Stage ${activeStep.n}/${DEFAULT_OFFBOARD_LIVE_STEPS.length}: ${activeStep.label}`
          : `Stage ${activeStep.n}/${DEFAULT_OFFBOARD_LIVE_STEPS.length}: ${activeStep.label} — ${activeStep.detail}`);

  return { steps, state, currentStage, activeStageNum: activeStep.n };
}

function formatElapsedMmSs(startedAtIso: string, completedAtIso?: string | null, nowMs?: number): string {
  const startMs = new Date(startedAtIso).getTime();
  if (Number.isNaN(startMs)) return '00:00';
  const endMs = completedAtIso ? new Date(completedAtIso).getTime() : (nowMs ?? Date.now());
  const totalSec = Math.max(0, Math.floor((endMs - startMs) / 1000));
  const mm = Math.floor(totalSec / 60);
  const ss = totalSec % 60;
  return `${String(mm).padStart(2, '0')}:${String(ss).padStart(2, '0')}`;
}

function LiveOffboardingStatusPanel({
  job,
  pollError,
  onCheckNow,
  onDismiss,
}: {
  job: PersistedLiveOffboardJob;
  pollError: string | null;
  onCheckNow: () => void;
  onDismiss: () => void;
}) {
  const [showLogs, setShowLogs] = useState(job.state === 'Failed' || job.state === 'CompletedWithWarnings');
  const [copiedLog, setCopiedLog] = useState(false);
  const [copiedTicket, setCopiedTicket] = useState(false);
  const [tickNow, setTickNow] = useState(() => Date.now());

  useEffect(() => {
    if (job.state !== 'Running') return;
    const id = setInterval(() => setTickNow(Date.now()), 1_000);
    return () => clearInterval(id);
  }, [job.state]);

  useEffect(() => {
    if (job.state === 'Failed' || job.state === 'CompletedWithWarnings') {
      setShowLogs(true);
    }
  }, [job.state]);

  const steps = job.steps.length === DEFAULT_OFFBOARD_LIVE_STEPS.length ? job.steps : DEFAULT_OFFBOARD_LIVE_STEPS;
  const finishedCount = steps.filter(
    (s) => s.status === 'completed' || s.status === 'warning' || s.status === 'skipped',
  ).length;
  const progressPct =
    job.state === 'Completed' || job.state === 'CompletedWithWarnings'
      ? 100
      : Math.max(6, Math.round((finishedCount / steps.length) * 100));
  const elapsedStr = formatElapsedMmSs(job.startedAt, job.state === 'Running' ? null : job.completedAt ?? job.updatedAt, tickNow);

  const meta =
    job.state === 'Completed'
      ? {
          headerBg: 'bg-[#327864]',
          badgeBg: 'bg-white/20 text-white',
          label: 'Completed',
          barBg: 'bg-[#327864]',
        }
      : job.state === 'CompletedWithWarnings'
        ? {
            headerBg: 'bg-amber-600',
            badgeBg: 'bg-white/20 text-white',
            label: 'Completed with Warnings',
            barBg: 'bg-amber-500',
          }
        : job.state === 'Failed'
          ? {
              headerBg: 'bg-red-700',
              badgeBg: 'bg-white/20 text-white',
              label: 'Offboarding Failed',
              barBg: 'bg-red-600',
            }
          : {
              headerBg: 'bg-[#4C4256]',
              badgeBg: 'bg-[#A0DDCF]/25 text-[#A0DDCF]',
              label: 'Running Live on KEITH-DC01',
              barBg: 'bg-[#327864]',
            };

  const copyText = async (text: string, kind: 'log' | 'ticket') => {
    try {
      await navigator.clipboard.writeText(text);
      if (kind === 'log') {
        setCopiedLog(true);
        setTimeout(() => setCopiedLog(false), 1800);
      } else {
        setCopiedTicket(true);
        setTimeout(() => setCopiedTicket(false), 1800);
      }
    } catch {
      /* ignore clipboard error */
    }
  };

  const ticketFallback =
    job.dqTicketText?.trim() ||
    [
      `KEITH Offboarding (${job.action}) - ${job.employeeDisplayName} (${job.employeeEmail || job.employeeAlias})`,
      `Status: ${job.state} | Job ID: ${job.remoteJobId}`,
      ...steps.map((s) => `Stage ${s.n}/${steps.length} ${s.label}: [${s.status.toUpperCase()}] ${s.detail}`),
    ].join('\n');

  return (
    <section
      data-testid="live-offboarding-status-panel"
      className="overflow-hidden rounded-2xl border border-[#4C4256]/25 bg-white shadow-sm"
    >
      <div className={`flex flex-wrap items-center justify-between gap-3 px-5 py-3.5 text-white ${meta.headerBg}`}>
        <div className="flex items-center gap-2.5">
          {job.state === 'Running' ? (
            <LoaderCircle className="h-5 w-5 shrink-0 animate-spin text-[#A0DDCF]" />
          ) : job.state === 'Completed' ? (
            <CircleCheck className="h-5 w-5 shrink-0 text-[#A0DDCF]" />
          ) : job.state === 'Failed' ? (
            <CircleX className="h-5 w-5 shrink-0 text-red-200" />
          ) : (
            <TriangleAlert className="h-5 w-5 shrink-0 text-amber-200" />
          )}
          <div>
            <div className="flex flex-wrap items-center gap-2">
              <h3 className="text-sm font-bold">
                Live Offboarding — {job.employeeDisplayName}
              </h3>
              <span className={`rounded-full px-2.5 py-0.5 text-[10.5px] font-bold ${meta.badgeBg}`}>
                {meta.label}
              </span>
              <span className="inline-flex items-center gap-1 rounded-full bg-black/20 px-2 py-0.5 font-mono text-[10.5px] text-white/95">
                <Clock className="h-3 w-3" /> {elapsedStr}
              </span>
              {job.dqEmailSent && (
                <span className="inline-flex items-center gap-1 rounded-full bg-[#A0DDCF] px-2 py-0.5 text-[10px] font-bold text-[#1f1b24]">
                  <Mail className="h-3 w-3" /> DQ Email Sent
                </span>
              )}
            </div>
            <p className="mt-0.5 text-[11px] text-white/85">
              {job.employeeEmail || `${job.employeeAlias}@keithteam.com`} · {job.currentStage}
            </p>
          </div>
        </div>

        <div className="flex flex-wrap items-center gap-2">
          <button
            type="button"
            onClick={onCheckNow}
            className="inline-flex items-center gap-1 rounded-lg border border-white/25 bg-white/10 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-white/20"
          >
            <RotateCcw className="h-3 w-3" /> Check Now
          </button>
          {job.state !== 'Running' && (
            <button
              type="button"
              onClick={onDismiss}
              data-testid="dismiss-live-offboard-panel"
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
              {finishedCount} of {steps.length} offboarding stages finished
              {job.state === 'Running' ? ' · Auto-polling KEITH-DC01 every 3s' : ''}
            </span>
            <span className="font-mono font-bold text-[#4C4256]">{progressPct}%</span>
          </div>
          <div className="h-2 w-full overflow-hidden rounded-full bg-gray-100">
            <div
              className={`h-full rounded-full transition-all duration-500 ${meta.barBg}`}
              style={{ width: `${progressPct}%` }}
            />
          </div>
        </div>

        {job.error && (
          <div className="rounded-lg border border-red-300 bg-red-50 px-3 py-2 text-xs font-semibold text-red-900">
            Error: {job.error}
          </div>
        )}

        {pollError && job.state === 'Running' && (
          <div className="rounded-lg border border-amber-200 bg-amber-50 px-3 py-2 text-xs font-medium text-amber-900">
            Status polling note: {pollError} (retrying every 3s…)
          </div>
        )}

        {/* 2-Column 9-Stage Grid */}
        <ol className="grid grid-cols-1 gap-2 md:grid-cols-2">
          {steps.map((step) => {
            const isDone = step.status === 'completed';
            const isRun = step.status === 'running';
            const isWarn = step.status === 'warning';
            const isFail = step.status === 'failed';
            const isSkip = step.status === 'skipped';
            return (
              <li
                key={step.key}
                data-testid={`offboard-live-stage-${step.n}`}
                className={`flex items-start gap-2.5 rounded-xl border px-3 py-2.5 text-xs ${
                  isFail
                    ? 'border-red-300 bg-red-50/75'
                    : isWarn
                      ? 'border-amber-300 bg-amber-50/75'
                      : isRun
                        ? 'border-[#327864]/45 bg-[#327864]/5 ring-1 ring-[#327864]/20'
                        : isDone
                          ? 'border-emerald-200 bg-emerald-50/40'
                          : 'border-gray-200 bg-[#F8FAFC]'
                }`}
              >
                <span className="mt-0.5 shrink-0">
                  {isDone ? (
                    <CircleCheck className="h-4 w-4 text-[#327864]" />
                  ) : isRun ? (
                    <LoaderCircle className="h-4 w-4 animate-spin text-[#327864]" />
                  ) : isWarn ? (
                    <TriangleAlert className="h-4 w-4 text-amber-600" />
                  ) : isFail ? (
                    <CircleX className="h-4 w-4 text-red-600" />
                  ) : isSkip ? (
                    <CircleMinus className="h-4 w-4 text-gray-400" />
                  ) : (
                    <span className="inline-flex h-4 w-4 items-center justify-center rounded-full border border-gray-300 bg-white text-[10px] font-bold text-gray-500">
                      {step.n}
                    </span>
                  )}
                </span>
                <div className="min-w-0 flex-1">
                  <div className="flex flex-wrap items-center justify-between gap-1">
                    <span className="font-bold text-[#4C4256]">
                      {step.n}. {step.label}
                    </span>
                    <span
                      className={`rounded-full px-1.5 py-0.5 text-[9.5px] font-bold uppercase ${
                        isDone
                          ? 'bg-[#327864]/15 text-[#327864]'
                          : isRun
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

        {/* Clickable Execution Log Drawer + Copy Log / Copy DQ Ticket Output */}
        <div className="flex flex-wrap items-center justify-between gap-2 border-t border-gray-100 pt-2.5">
          <button
            type="button"
            onClick={() => setShowLogs((v) => !v)}
            data-testid="toggle-live-offboard-log"
            className="text-[11px] font-bold text-[#536E83] hover:underline"
          >
            {showLogs ? 'Hide' : 'Show'} Live KEITH-DC01 Execution Log ({job.lines.length} lines)
          </button>
          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={() => void copyText(job.lines.join('\n') || 'No log lines yet.', 'log')}
              className="inline-flex items-center gap-1 rounded-lg border border-gray-300 bg-white px-2.5 py-1 text-[11px] font-semibold text-[#4C4256] hover:bg-gray-50"
            >
              {copiedLog ? <Check className="h-3 w-3 text-[#327864]" /> : <ClipboardCopy className="h-3 w-3" />}
              {copiedLog ? 'Copied Log' : 'Copy Log'}
            </button>
            <button
              type="button"
              onClick={() => void copyText(ticketFallback, 'ticket')}
              className="inline-flex items-center gap-1 rounded-lg border border-[#327864]/40 bg-[#327864]/8 px-2.5 py-1 text-[11px] font-bold text-[#327864] hover:bg-[#327864] hover:text-white"
            >
              {copiedTicket ? <Check className="h-3 w-3" /> : <ClipboardCopy className="h-3 w-3" />}
              {copiedTicket ? 'Copied DQ Output' : 'Copy DQ Ticket Output'}
            </button>
          </div>
        </div>

        {showLogs && (
          <pre className="max-h-56 overflow-y-auto rounded-xl bg-[#1f1b24] p-3 font-mono text-[11px] leading-relaxed text-[#E5E7EB]">
            {job.lines.length > 0 ? job.lines.join('\n') : 'Waiting for first KEITH-DC01 stage update…'}
          </pre>
        )}
      </div>
    </section>
  );
}

/** Fetches live job progress from `/api/job-status?jobId=<jobId>`, staying same-origin on HTTPS. */
export async function fetchKeithJobStatus(jobId: string): Promise<KeithDc01JobStatusResponse | null> {
  const q = `?jobId=${encodeURIComponent(jobId)}`;
  const urls = isSameOriginHttpsPortal()
    ? [`${KEITH_JOB_STATUS_PROXY_URL}${q}`]
    : [`${KEITH_JOB_STATUS_PROXY_URL}${q}`, `${KEITH_JOB_STATUS_DIRECT_URL}${q}`];

  for (const url of urls) {
    try {
      const res = await fetch(url, {
        method: 'GET',
        headers: { Accept: 'application/json' },
        cache: 'no-store',
        signal: AbortSignal.timeout(8_000),
      });
      if (!res.ok) continue;
      const ct = res.headers.get('content-type') ?? '';
      const text = await res.text();
      if (/text\/html/i.test(ct) || /^\s*<!doctype html/i.test(text)) continue;
      const parsed = JSON.parse(text) as Partial<KeithDc01JobStatusResponse>;
      if (parsed && typeof parsed === 'object' && typeof parsed.status === 'string') {
        const st = parsed.status.toLowerCase();
        const normStatus: KeithDc01JobStatusResponse['status'] =
          st === 'completed' || st === 'done' || st === 'succeeded' || st === 'success'
            ? 'completed'
            : st === 'failed' || st === 'error'
              ? 'failed'
              : st === 'running' || st === 'in_progress'
                ? 'running'
                : 'queued';
        return {
          jobId: String(parsed.jobId ?? jobId),
          employeeAlias: typeof parsed.employeeAlias === 'string' ? parsed.employeeAlias : undefined,
          employeeDisplayName: typeof parsed.employeeDisplayName === 'string' ? parsed.employeeDisplayName : undefined,
          employeeEmail: typeof parsed.employeeEmail === 'string' ? parsed.employeeEmail : undefined,
          action: typeof parsed.action === 'string' ? parsed.action : undefined,
          status: normStatus,
          state:
            parsed.state === 'Running' ||
            parsed.state === 'Completed' ||
            parsed.state === 'CompletedWithWarnings' ||
            parsed.state === 'Failed'
              ? parsed.state
              : undefined,
          currentStage: typeof parsed.currentStage === 'string' ? parsed.currentStage : undefined,
          startedAt: typeof parsed.startedAt === 'string' ? parsed.startedAt : undefined,
          updatedAt: typeof parsed.updatedAt === 'string' ? parsed.updatedAt : new Date().toISOString(),
          completedAt: typeof parsed.completedAt === 'string' ? parsed.completedAt : null,
          dqEmailSent: typeof parsed.dqEmailSent === 'boolean' ? parsed.dqEmailSent : undefined,
          dqTicketText: typeof parsed.dqTicketText === 'string' ? parsed.dqTicketText : undefined,
          steps: Array.isArray(parsed.steps) ? parsed.steps : undefined,
          lines: Array.isArray(parsed.lines) ? parsed.lines.map((l) => String(l)) : [],
          error: typeof parsed.error === 'string' && parsed.error.trim() ? parsed.error.trim() : null,
        };
      }
    } catch {
      /* try next url */
    }
  }
  return null;
}

const STEP_LINE_MATCHERS: readonly { n: number; re: RegExp }[] = [
  { n: 1, re: /\b(?:step\s*1|1\)|\[1\/9\]|on-prem\s*ad|disable-adaccount|disabled\s*users|move-adobject|duo\s*users)\b/i },
  { n: 2, re: /\b(?:step\s*2|2\)|\[2\/9\]|hybrid\s*sync|start-adsyncsynccycle|delta\s*sync|adsync)\b/i },
  { n: 3, re: /\b(?:step\s*3|3\)|\[3\/9\]|shared\s*mailbox|sharedmailbox|set-mailbox.*shared|restore-mgdirectorydeleteditem|deleted\s*items|cloud\s*account)\b/i },
  { n: 4, re: /\b(?:step\s*4|4\)|\[4\/9\]|sign-in\s*block|accountenabled|revoke-mgusersigninsession|revokesigninsessions|mobile\s*device|refresh\s*token)\b/i },
  { n: 5, re: /\b(?:step\s*5|5\)|\[5\/9\]|teams\s*phone|csphonenumberassignment|voiceroutingpolicy|microsoft\s*teams)\b/i },
  { n: 6, re: /\b(?:step\s*6|6\)|\[6\/9\]|distribution\s*list|m365\s*group|unified\s*group|shared\s*mailbox\s*permission|group\s*cleanup|dl\s*removed|mg\s*removed)\b/i },
  { n: 7, re: /\b(?:step\s*7|7\)|\[7\/9\]|handover|fullaccess|sendas|auto-reply|autoreply|forwarding|delegate)\b/i },
  { n: 8, re: /\b(?:step\s*8|8\)|\[8\/9\]|hide\s*from\s*gal|hiddenfromaddresslists|msexchhidefromaddresslists|unassign.*license|assignlicense|licensing|office.*disabled)\b/i },
  { n: 9, re: /\b(?:step\s*9|9\)|\[9\/9\]|dynamic\s*quest|dynamicquest|receipt|m365\s*backup|sendmail|handoff\s*email)\b/i },
];

/**
 * Maps Keith-DC01's `{ status, lines, error, updatedAt }` onto the 9 Execution Tracker steps
 * so each step transitions from QUEUED -> RUNNING -> SUCCESS / WARNING / SKIPPED / ERROR live.
 */
export function mapJobStatusLinesToSteps(
  baseSteps: ExecStep[],
  plan: ExecutionPlanStep[],
  jobStatus: KeithDc01JobStatusResponse,
): ExecStep[] {
  const at = jobStatus.updatedAt || new Date().toISOString();
  const hasStructuredOrStageLines =
    (Array.isArray(jobStatus.steps) && jobStatus.steps.length > 0) ||
    (Array.isArray(jobStatus.lines) && jobStatus.lines.some((l) => /\[Stage\s+(?:10|[1-9])\/(?:9|10)\]/i.test(l)));

  if (hasStructuredOrStageLines) {
    const built = buildLiveOffboardSteps(jobStatus);
    return built.steps.map((ls, idx) => {
      const base = baseSteps[idx];
      const mappedStatus: ExecStepStatus =
        ls.status === 'completed'
          ? 'success'
          : ls.status === 'failed'
            ? 'error'
            : ls.status === 'warning'
              ? 'warning'
              : ls.status === 'skipped'
                ? 'skipped'
                : ls.status === 'running'
                  ? 'running'
                  : 'pending';
      return {
        n: ls.n,
        title: ls.label,
        description: base?.description ?? ls.label,
        status: mappedStatus,
        result: ls.detail,
        at,
      };
    });
  }

  const lines = jobStatus.lines ?? [];
  const buckets = new Map<number, { level: 'info' | 'success' | 'warning' | 'skipped' | 'error'; text: string }[]>();
  for (let n = 1; n <= 9; n++) buckets.set(n, []);

  let currentStep = 1;
  for (const rawLine of lines) {
    const line = rawLine.trim();
    if (!line) continue;

    // Detect explicit or keyword step number
    const explicit = line.match(/(?:\bstep\s*([1-9])\b|\[([1-9])\/9\]|^([1-9])\))/i);
    let matchedStep = explicit ? Number(explicit[1] || explicit[2] || explicit[3]) : 0;
    if (!matchedStep) {
      for (const m of STEP_LINE_MATCHERS) {
        if (m.re.test(line)) {
          matchedStep = m.n;
          break;
        }
      }
    }
    if (matchedStep >= 1 && matchedStep <= 9) {
      currentStep = matchedStep;
    }

    const level: 'info' | 'success' | 'warning' | 'skipped' | 'error' = /^\[(?:ERROR|FAIL|FATAL)\]/i.test(line)
      ? 'error'
      : /^\[(?:WARN|WARNING)\]/i.test(line)
        ? 'warning'
        : /^\[(?:SKIP|SKIPPED)\]/i.test(line)
          ? 'skipped'
          : /^\[(?:SUCCESS|OK|DONE|VERIFIED)\]/i.test(line)
            ? 'success'
            : 'info';

    const cleanText = line.replace(/^\[[A-Z0-9_ -]+\]\s*/i, '').trim() || line;
    buckets.get(currentStep)?.push({ level, text: cleanText });
  }

  // Highest step that has any log lines
  let highestTouched = 0;
  for (let n = 1; n <= 9; n++) {
    if ((buckets.get(n)?.length ?? 0) > 0) highestTouched = n;
  }

  return baseSteps.map((s, idx) => {
    const stepPlan = plan[idx];
    const entries = buckets.get(s.n) ?? [];
    const lastEntry = entries[entries.length - 1];
    const hasError = entries.some((e) => e.level === 'error');
    const hasWarning = entries.some((e) => e.level === 'warning');
    const hasSkipped = entries.some((e) => e.level === 'skipped') || stepPlan.outcome === 'skipped';
    const hasSuccess = entries.some((e) => e.level === 'success');

    if (jobStatus.status === 'queued' && lines.length === 0) {
      return { ...s, status: 'queued', result: 'Queued on Keith-DC01 — waiting for worker…', at };
    }

    if (hasError) {
      const errMsg = entries.filter((e) => e.level === 'error').map((e) => e.text).join(' · ');
      return { ...s, status: 'error', result: errMsg || 'Failed on Keith-DC01.', at };
    }

    if (jobStatus.status === 'completed') {
      if (hasSkipped && !hasSuccess && !hasWarning) {
        return { ...s, status: 'skipped', result: lastEntry?.text || stepPlan.result, at };
      }
      if (hasWarning) {
        const warnMsg = entries.map((e) => e.text).join(' · ');
        return { ...s, status: 'warning', result: warnMsg || stepPlan.result, at };
      }
      return {
        ...s,
        status: stepPlan.outcome === 'skipped' && entries.length === 0 ? 'skipped' : 'success',
        result: lastEntry?.text || stepPlan.result,
        at,
      };
    }

    if (jobStatus.status === 'failed') {
      const targetFailStep = highestTouched || 1;
      if (s.n === targetFailStep) {
        return {
          ...s,
          status: 'error',
          result: jobStatus.error || lastEntry?.text || 'Execution failed on Keith-DC01.',
          at,
        };
      }
      if (s.n < targetFailStep) {
        return {
          ...s,
          status: hasWarning ? 'warning' : hasSkipped ? 'skipped' : 'success',
          result: lastEntry?.text || stepPlan.result,
          at,
        };
      }
      return { ...s, status: 'pending', result: 'Not executed due to earlier failure.', at };
    }

    // status === 'running' (or 'queued' with partial lines)
    const activeStep = highestTouched || 1;
    if (s.n < activeStep) {
      return {
        ...s,
        status: hasWarning ? 'warning' : hasSkipped ? 'skipped' : 'success',
        result: lastEntry?.text || stepPlan.result,
        at,
      };
    }
    if (s.n === activeStep) {
      if (hasSuccess && s.n < 9) {
        return {
          ...s,
          status: hasWarning ? 'warning' : 'success',
          result: lastEntry?.text || stepPlan.result,
          at,
        };
      }
      return {
        ...s,
        status: 'running',
        result: lastEntry?.text || stepPlan.description,
        at,
      };
    }
    return { ...s, status: 'queued', result: 'Queued on Keith-DC01…', at };
  });
}

/* ========================================================================== */
/*  Small UI helpers (internal)                                               */
/* ========================================================================== */

function filterUsers(users: EntraUser[], query: string): EntraUser[] {
  const tokens = query.toLowerCase().split(/\s+/).filter(Boolean);
  if (tokens.length === 0) return users;
  return users.filter((u) => {
    const haystack = `${u.displayName} ${u.alias} ${u.mail} ${u.jobTitle} ${u.department}`.toLowerCase();
    return tokens.every((t) => haystack.includes(t));
  });
}

/**
 * Scrolls only the nearest scrollable ancestor so `el` is at its top. Unlike
 * Element.scrollIntoView(), this never scrolls the overflow-hidden dialog shell
 * (which would push the header out of view).
 */
function scrollIntoNearestScroller(el: HTMLElement) {
  let p = el.parentElement;
  while (p) {
    const oy = getComputedStyle(p).overflowY;
    if ((oy === 'auto' || oy === 'scroll') && p.scrollHeight > p.clientHeight) {
      const top = el.getBoundingClientRect().top - p.getBoundingClientRect().top + p.scrollTop - 16;
      p.scrollTo({ top: Math.max(0, top), behavior: 'smooth' });
      return;
    }
    p = p.parentElement;
  }
}

async function copyText(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    try {
      const ta = document.createElement('textarea');
      ta.value = text;
      ta.style.position = 'fixed';
      ta.style.opacity = '0';
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand('copy');
      ta.remove();
      return ok;
    } catch {
      return false;
    }
  }
}

function QuestionCard({
  title,
  icon,
  description,
  headerAction,
  children,
}: {
  title: string;
  icon: ReactNode;
  description?: string;
  headerAction?: ReactNode;
  children: ReactNode;
}) {
  return (
    <section className="rounded-lg border border-gray-200 bg-white p-4 shadow-sm">
      <div className="mb-3 flex flex-wrap items-start justify-between gap-2">
        <div className="flex items-start gap-3">
          <span className="flex h-7 w-7 shrink-0 items-center justify-center rounded-md bg-[#4C4256] text-white">
            {icon}
          </span>
          <div>
            <h3 className="text-sm font-semibold text-[#4C4256]">{title}</h3>
            {description && <p className="text-xs text-gray-500">{description}</p>}
          </div>
        </div>
        {headerAction && <div className="flex flex-wrap items-center gap-1.5">{headerAction}</div>}
      </div>
      {children}
    </section>
  );
}

function SegmentedControl<T extends string>({
  value,
  onChange,
  options,
  ariaLabel,
}: {
  value: T;
  onChange: (v: T) => void;
  options: { value: T; label: string; icon?: ReactNode }[];
  ariaLabel: string;
}) {
  return (
    <div role="radiogroup" aria-label={ariaLabel} className="flex w-full flex-col gap-1 rounded-lg bg-gray-100 p-1 sm:flex-row">
      {options.map((opt) => {
        const active = opt.value === value;
        return (
          <button
            key={opt.value}
            type="button"
            role="radio"
            aria-checked={active}
            onClick={() => onChange(opt.value)}
            className={`flex flex-1 items-center justify-center gap-1.5 rounded-md px-3 py-2 text-sm font-medium transition focus:outline-none focus-visible:ring-2 focus-visible:ring-[#327864]/50 ${
              active ? 'bg-white text-[#327864] shadow ring-1 ring-[#327864]/30' : 'text-gray-600 hover:text-[#4C4256]'
            }`}
          >
            {opt.icon}
            {opt.label}
          </button>
        );
      })}
    </div>
  );
}

function ToggleSwitch({
  checked,
  onChange,
  label,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: string;
}) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      onClick={() => onChange(!checked)}
      className="flex w-full items-center justify-between gap-3 rounded-md text-left focus:outline-none focus-visible:ring-2 focus-visible:ring-[#327864]/50"
    >
      <span className="text-sm font-medium text-[#1f1b24]">{label}</span>
      <span
        className={`relative inline-flex h-6 w-11 shrink-0 items-center rounded-full transition ${
          checked ? 'bg-[#327864]' : 'bg-gray-300'
        }`}
      >
        <span
          className={`inline-block h-5 w-5 transform rounded-full bg-white shadow transition ${
            checked ? 'translate-x-5' : 'translate-x-0.5'
          }`}
        />
      </span>
    </button>
  );
}

function CheckboxRow({
  checked,
  onChange,
  label,
  icon,
}: {
  checked: boolean;
  onChange: (v: boolean) => void;
  label: string;
  icon: ReactNode;
}) {
  return (
    <label className="flex cursor-pointer items-center gap-2.5 text-sm font-medium text-[#1f1b24]">
      <input
        type="checkbox"
        checked={checked}
        onChange={(e) => onChange(e.target.checked)}
        className="h-4 w-4 rounded border-gray-300 accent-[#327864]"
      />
      <span className="text-[#4C4256]/70">{icon}</span>
      {label}
    </label>
  );
}

function FieldLabel({ htmlFor, children }: { htmlFor?: string; children: ReactNode }) {
  return (
    <label htmlFor={htmlFor} className="mb-1 block text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">
      {children}
    </label>
  );
}

/** Inline amber helper text shown under a field that is blocking submission. */
function FieldWarning({ children, testId }: { children: ReactNode; testId?: string }) {
  return (
    <p className="mt-1 flex items-center gap-1 text-xs font-medium text-amber-700" data-testid={testId}>
      <TriangleAlert className="h-3.5 w-3.5 shrink-0" aria-hidden="true" />
      {children}
    </p>
  );
}

/**
 * Searchable user combobox. Used directly for single-select pickers and as the
 * search box inside the multi-select delegate picker.
 */
function UserSearchInput({
  users,
  onPick,
  ariaLabel,
  placeholder,
  selectedLabel,
  onClear,
  keepOpenOnPick = false,
  inputId,
}: {
  users: EntraUser[];
  onPick: (alias: string) => void;
  ariaLabel: string;
  placeholder: string;
  /** Text shown in the closed input when a value is selected (single-select). */
  selectedLabel?: string;
  onClear?: () => void;
  /** Multi-select mode keeps the list open after each pick. */
  keepOpenOnPick?: boolean;
  inputId?: string;
}) {
  const listId = useId();
  const inputRef = useRef<HTMLInputElement>(null);
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState('');
  const [activeIndex, setActiveIndex] = useState(0);

  const results = useMemo(() => filterUsers(users, query), [users, query]);
  const safeIndex = Math.min(activeIndex, Math.max(results.length - 1, 0));

  const pick = (u: EntraUser) => {
    onPick(u.alias);
    setQuery('');
    setActiveIndex(0);
    if (!keepOpenOnPick) {
      setOpen(false);
      inputRef.current?.blur();
    }
  };

  const optionId = (alias: string) => `${listId}-opt-${alias}`;

  return (
    <div className="relative">
      <Search className="pointer-events-none absolute left-2.5 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" aria-hidden="true" />
      <input
        ref={inputRef}
        id={inputId}
        type="text"
        role="combobox"
        aria-label={ariaLabel}
        aria-expanded={open}
        aria-controls={listId}
        aria-autocomplete="list"
        aria-activedescendant={open && results[safeIndex] ? optionId(results[safeIndex].alias) : undefined}
        autoComplete="off"
        value={open ? query : selectedLabel ?? ''}
        placeholder={open && selectedLabel ? 'Type to search…' : placeholder}
        onFocus={() => setOpen(true)}
        onClick={() => setOpen(true)}
        onBlur={() => {
          setOpen(false);
          setQuery('');
        }}
        onChange={(e) => {
          setQuery(e.target.value);
          setActiveIndex(0);
          setOpen(true);
        }}
        onKeyDown={(e) => {
          if (e.key === 'ArrowDown') {
            e.preventDefault();
            setOpen(true);
            setActiveIndex(Math.min(safeIndex + 1, results.length - 1));
          } else if (e.key === 'ArrowUp') {
            e.preventDefault();
            setActiveIndex(Math.max(safeIndex - 1, 0));
          } else if (e.key === 'Enter') {
            if (open && results[safeIndex]) {
              e.preventDefault();
              pick(results[safeIndex]);
            }
          } else if (e.key === 'Escape' && open) {
            // Prevent the modal-level Escape handler from closing the dialog.
            e.preventDefault();
            setOpen(false);
            setQuery('');
          }
        }}
        className={`w-full rounded-md border border-gray-300 bg-white py-2 pl-8 text-sm text-[#1f1b24] placeholder:text-gray-400 focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/30 ${
          selectedLabel && onClear ? 'pr-8' : 'pr-3'
        }`}
      />
      {selectedLabel && onClear && !open && (
        <button
          type="button"
          onClick={onClear}
          aria-label={`Clear ${ariaLabel}`}
          className="absolute right-2 top-1/2 -translate-y-1/2 rounded p-0.5 text-gray-400 hover:bg-gray-100 hover:text-gray-600"
        >
          <X className="h-4 w-4" />
        </button>
      )}
      {open && (
        <ul
          id={listId}
          role="listbox"
          className="absolute z-30 mt-1 max-h-60 w-full overflow-auto rounded-md border border-gray-200 bg-white py-1 text-sm shadow-lg"
        >
          {results.length === 0 ? (
            <li className="px-3 py-2 text-gray-500">No matching users</li>
          ) : (
            results.map((u, i) => (
              <li
                key={u.alias}
                id={optionId(u.alias)}
                role="option"
                aria-selected={i === safeIndex}
                onMouseDown={(e) => e.preventDefault()}
                onMouseEnter={() => setActiveIndex(i)}
                onClick={() => pick(u)}
                className={`cursor-pointer px-3 py-2 ${i === safeIndex ? 'bg-[#327864]/10' : ''}`}
              >
                <div className="font-medium text-[#1f1b24]">
                  {u.displayName} <span className="text-xs font-normal text-gray-500">({u.alias})</span>
                </div>
                <div className="text-xs text-gray-500">
                  {u.jobTitle} · {u.department}
                </div>
              </li>
            ))
          )}
        </ul>
      )}
    </div>
  );
}

function UserMultiPicker({
  users,
  selected,
  onChange,
  ariaLabel,
  usersByAlias,
}: {
  users: EntraUser[];
  selected: string[];
  onChange: (aliases: string[]) => void;
  ariaLabel: string;
  usersByAlias: Map<string, EntraUser>;
}) {
  const available = users.filter((u) => !selected.includes(u.alias));
  return (
    <div className="space-y-2">
      {selected.length > 0 && (
        <ul className="flex flex-wrap gap-1.5" aria-label="Selected delegates">
          {selected.map((alias) => {
            const u = usersByAlias.get(alias);
            const name = u?.displayName ?? alias;
            return (
              <li
                key={alias}
                className="inline-flex items-center gap-1 rounded-full border border-[#327864]/30 bg-[#327864]/10 py-0.5 pl-2.5 pr-1 text-xs font-medium text-[#327864]"
              >
                {name} <span className="font-normal text-[#327864]/70">({alias})</span>
                <button
                  type="button"
                  onClick={() => onChange(selected.filter((a) => a !== alias))}
                  aria-label={`Remove ${name}`}
                  className="rounded-full p-0.5 hover:bg-[#327864]/20"
                >
                  <X className="h-3 w-3" />
                </button>
              </li>
            );
          })}
        </ul>
      )}
      <UserSearchInput
        users={available}
        onPick={(alias) => onChange([...selected, alias])}
        ariaLabel={ariaLabel}
        placeholder={selected.length ? 'Add another delegate…' : 'Search users to add as delegates…'}
        keepOpenOnPick
      />
    </div>
  );
}

function SummaryPill({ label, value, tone = 'neutral' }: { label: string; value: string; tone?: 'neutral' | 'green' | 'sky' }) {
  const toneClass =
    tone === 'green'
      ? 'border-[#327864]/30 bg-[#327864]/10 text-[#327864]'
      : tone === 'sky'
        ? 'border-sky-200 bg-sky-50 text-sky-800'
        : 'border-gray-200 bg-gray-50 text-[#1f1b24]';
  return (
    <span className={`inline-flex items-center gap-1 rounded-full border px-2.5 py-1 text-xs ${toneClass}`}>
      <span className="opacity-70">{label}:</span>
      <span className="font-semibold">{value}</span>
    </span>
  );
}

/* ========================================================================== */
/*  M3 panels                                                                 */
/* ========================================================================== */

type QuickFillStatus =
  | { kind: 'idle' }
  | { kind: 'loading' }
  | { kind: 'done'; source: 'gemini' | 'local' | 'local-fallback'; result: QuickFillResult; error?: string }
  | { kind: 'empty' };

function describeQuickFill(r: QuickFillResult, byAlias: Map<string, EntraUser>): string[] {
  const name = (a: string) => byAlias.get(a)?.displayName ?? a;
  const lines = [
    `Employee: ${r.employeeAlias ? name(r.employeeAlias) : '—'}`,
    `Timing: ${r.executionMode === 'Scheduled' ? `Scheduled ${r.scheduledTime ? formatScheduled(r.scheduledTime) : '(time needed)'}` : 'Immediate'}`,
    `Action: ${r.action === 'ConvertToShared' ? 'Convert to Shared' : 'Delete Mailbox'}`,
  ];
  if (r.delegateAliases.length) lines.push(`Delegates: ${r.delegateAliases.map(name).join(', ')}`);
  if (r.forwardToAlias) lines.push(`Forward to: ${name(r.forwardToAlias)}`);
  if (r.action === 'ConvertToShared') {
    lines.push(
      r.setAutoReply
        ? `Auto-Reply: On · ${r.useCustomAutoReply ? 'Custom' : 'Standard'}${r.replyContactAlias ? ` · Contact ${name(r.replyContactAlias)}` : ''}`
        : 'Auto-Reply: Off',
    );
  }
  return lines;
}

function QuickFillPanel({
  usersList,
  usersByAlias,
  geminiApiKey,
  onApply,
}: {
  usersList: EntraUser[];
  usersByAlias: Map<string, EntraUser>;
  geminiApiKey: string;
  onApply: (r: QuickFillResult) => void;
}) {
  const textId = useId();
  const [open, setOpen] = useState(false);
  const [text, setText] = useState('');
  const [status, setStatus] = useState<QuickFillStatus>({ kind: 'idle' });
  const hasKey = geminiApiKey.length > 0;
  const busy = status.kind === 'loading';

  const extract = async () => {
    if (!text.trim()) {
      setStatus({ kind: 'empty' });
      return;
    }
    setStatus({ kind: 'loading' });
    const now = new Date();
    if (hasKey) {
      try {
        const result = await extractOffboardFieldsWithGemini(geminiApiKey, text, usersList, now);
        onApply(result);
        setStatus({ kind: 'done', source: 'gemini', result });
        return;
      } catch (err) {
        const result = extractOffboardFieldsLocally(text, usersList, now);
        onApply(result);
        const message = err instanceof Error ? err.message : String(err);
        setStatus({ kind: 'done', source: 'local-fallback', result, error: message.slice(0, 180) });
        return;
      }
    }
    const result = extractOffboardFieldsLocally(text, usersList, now);
    onApply(result);
    setStatus({ kind: 'done', source: 'local', result });
  };

  return (
    <section className="overflow-hidden rounded-lg border border-[#4C4256]/20 bg-white shadow-sm" data-testid="quickfill-panel">
      <button
        type="button"
        onClick={() => setOpen((o) => !o)}
        aria-expanded={open}
        className="flex w-full items-center justify-between gap-3 bg-gradient-to-r from-[#4C4256]/[0.06] to-[#327864]/[0.08] px-4 py-2.5 text-left hover:from-[#4C4256]/10 hover:to-[#327864]/10"
      >
        <span className="flex items-center gap-2">
          <Sparkles className="h-4 w-4 text-[#327864]" aria-hidden="true" />
          <span className="text-sm font-semibold text-[#4C4256]">AI Quick-Fill from Ticket / SAR Form</span>
          <span
            className={`rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide ${
              hasKey ? 'bg-[#327864]/15 text-[#327864]' : 'bg-gray-200 text-gray-600'
            }`}
          >
            {hasKey ? `Gemini · ${KEITH_QUICKFILL_MODEL}` : 'Local parser · no API key'}
          </span>
        </span>
        <ChevronDown className={`h-4 w-4 text-[#4C4256] transition ${open ? 'rotate-180' : ''}`} aria-hidden="true" />
      </button>

      {open && (
        <div className="space-y-3 border-t border-gray-100 px-4 py-3">
          <div>
            <FieldLabel htmlFor={textId}>Paste ticket, email, or SAR form text</FieldLabel>
            <textarea
              id={textId}
              rows={3}
              value={text}
              onChange={(e) => setText(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
                  e.preventDefault();
                  void extract();
                }
              }}
              placeholder="e.g. Please offboard Jane Doe effective 11/14 at 5 PM. Convert to shared, forward to her manager…"
              className="w-full resize-y rounded-md border border-gray-300 bg-white px-3 py-2 text-sm text-[#1f1b24] placeholder:text-gray-400 focus:border-[#327864] focus:outline-none focus:ring-2 focus:ring-[#327864]/30"
            />
          </div>
          <div className="flex flex-wrap items-center gap-2">
            <button
              type="button"
              onClick={() => setText(KEITH_SAMPLE_TICKET)}
              className="inline-flex items-center gap-1.5 rounded-md border border-gray-300 bg-white px-3 py-1.5 text-xs font-medium text-[#4C4256] hover:bg-gray-50"
            >
              <FileText className="h-3.5 w-3.5" aria-hidden="true" /> Load Sample Ticket
            </button>
            <button
              type="button"
              onClick={() => void extract()}
              disabled={busy}
              className="inline-flex items-center gap-1.5 rounded-md bg-[#4C4256] px-3 py-1.5 text-xs font-semibold text-white hover:bg-[#3d3546] disabled:cursor-wait disabled:opacity-60"
            >
              {busy ? (
                <LoaderCircle className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
              ) : (
                <WandSparkles className="h-3.5 w-3.5" aria-hidden="true" />
              )}
              Extract &amp; Auto-Fill Form
            </button>
            {text && (
              <button
                type="button"
                onClick={() => {
                  setText('');
                  setStatus({ kind: 'idle' });
                }}
                className="inline-flex items-center gap-1 rounded-md px-2 py-1.5 text-xs text-gray-500 hover:text-gray-700"
              >
                <Eraser className="h-3.5 w-3.5" aria-hidden="true" /> Clear
              </button>
            )}
            <span className="ml-auto text-[11px] text-gray-400">Ctrl+Enter to extract · Replaces current form answers</span>
          </div>

          {status.kind === 'empty' && <FieldWarning>Paste ticket text (or load the sample) first.</FieldWarning>}

          {status.kind === 'done' && (
            <div
              className={`rounded-md border px-3 py-2 text-xs ${
                status.source === 'local-fallback' ? 'border-amber-300 bg-amber-50' : 'border-[#327864]/30 bg-[#327864]/5'
              }`}
              data-testid="quickfill-result"
              data-source={status.source}
            >
              <p className="flex items-center gap-1 font-semibold text-[#1f1b24]">
                <Check className="h-3.5 w-3.5 text-[#327864]" aria-hidden="true" />
                {status.source === 'gemini' && `Form auto-filled with Gemini (${KEITH_QUICKFILL_MODEL}). Review before submitting.`}
                {status.source === 'local' && 'Form auto-filled with the local rules parser (VITE_GEMINI_API_KEY not set). Review before submitting.'}
                {status.source === 'local-fallback' && 'Gemini request failed — form auto-filled with the local rules parser instead.'}
              </p>
              {status.error && <p className="mt-0.5 text-amber-800">Gemini error: {status.error}</p>}
              <div className="mt-1.5 flex flex-wrap gap-1">
                {describeQuickFill(status.result, usersByAlias).map((line) => (
                  <span key={line} className="rounded bg-white px-1.5 py-0.5 text-[11px] text-[#4C4256] ring-1 ring-gray-200">
                    {line}
                  </span>
                ))}
              </div>
              {status.result.notes.length > 0 && (
                <ul className="mt-1.5 list-disc space-y-0.5 pl-4 text-amber-800">
                  {status.result.notes.map((n) => (
                    <li key={n}>{n}</li>
                  ))}
                </ul>
              )}
            </div>
          )}
        </div>
      )}
    </section>
  );
}

function AutoReplyPreviewCard({
  isShared,
  autoReplyOn,
  mailbox,
  useCustom,
  html,
  missing,
  issues,
}: {
  isShared: boolean;
  autoReplyOn: boolean;
  mailbox: string;
  useCustom: boolean;
  html: string;
  missing: string[];
  issues: string[];
}) {
  const ready = isShared && autoReplyOn && missing.length === 0 && !!html;
  return (
    <section
      className="overflow-hidden rounded-lg bg-[#1f1f1f] text-gray-200 shadow-md ring-1 ring-black/40"
      data-testid="autoreply-preview"
    >
      {/* Purple → KEITH green accent bar */}
      <div className="h-1" style={{ background: 'linear-gradient(90deg, #6264A7 0%, #4C4256 50%, #327864 100%)' }} />
      <div className="flex items-center justify-between gap-2 border-b border-white/10 px-4 py-2.5">
        <div className="flex items-center gap-2">
          <Mail className="h-4 w-4 text-[#9ea2ff]" aria-hidden="true" />
          <h3 className="text-sm font-semibold text-white">Live Automatic Replies Preview</h3>
        </div>
        <span
          className={`rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide ${
            ready ? 'bg-[#327864]/30 text-[#7fd1b4]' : 'bg-white/10 text-gray-400'
          }`}
        >
          {!isShared ? 'N/A' : !autoReplyOn ? 'Off' : ready ? 'On' : 'Incomplete'}
        </span>
      </div>

      <div className="space-y-1 border-b border-white/5 px-4 py-2 text-[11px] text-gray-400">
        <p>
          <span className="text-gray-500">Mailbox:</span> {mailbox || '— select an employee in Q1 —'}
          {mailbox && isShared && <span className="ml-1 rounded bg-white/10 px-1 text-[10px] text-gray-300">Shared</span>}
        </p>
        {isShared && autoReplyOn && (
          <p>
            <span className="text-gray-500">Template:</span> {useCustom ? 'Custom Message' : 'Standard KEITH Transition Template'} ·{' '}
            <span className="text-gray-500">Audience:</span> Inside &amp; outside the organization
          </p>
        )}
      </div>

      <div className="px-4 py-4">
        {!isShared ? (
          <div className="flex items-center gap-2 text-sm text-gray-300" data-testid="autoreply-state">
            <MailX className="h-5 w-5 text-amber-400" aria-hidden="true" />
            No Auto-Reply — Mailbox will be deleted.
          </div>
        ) : !autoReplyOn ? (
          <div className="flex items-center gap-2 text-sm text-gray-300" data-testid="autoreply-state">
            <MailX className="h-5 w-5 text-gray-500" aria-hidden="true" />
            Auto-Reply is currently turned OFF for this Shared Mailbox.
          </div>
        ) : !ready ? (
          <div className="flex items-start gap-2 text-sm text-gray-300" data-testid="autoreply-state">
            <Info className="mt-0.5 h-4 w-4 shrink-0 text-[#9ea2ff]" aria-hidden="true" />
            <span>Waiting for: {missing.join(', ')}.</span>
          </div>
        ) : (
          <div className="space-y-3">
            <div
              className="rounded-md bg-[#2b2b2b] p-4 text-[13px] leading-relaxed text-gray-100 ring-1 ring-white/5"
              style={{ fontFamily: "'Segoe UI', system-ui, sans-serif" }}
              data-testid="autoreply-html"
              // Safe: every injected value is HTML-escaped by buildKeithAutoReplyHtml.
              dangerouslySetInnerHTML={{ __html: html }}
            />
            {issues.length === 0 ? (
              <span
                className="inline-flex items-center gap-1 rounded-full bg-[#327864]/25 px-2.5 py-1 text-[11px] font-semibold text-[#7fd1b4] ring-1 ring-[#327864]/50"
                data-testid="autoreply-verified"
              >
                <ShieldCheck className="h-3.5 w-3.5" aria-hidden="true" />
                Spacing &amp; Placeholders Verified (No raw placeholders)
              </span>
            ) : (
              <div
                className="rounded-md bg-amber-500/15 px-2.5 py-1.5 text-[11px] font-medium text-amber-300 ring-1 ring-amber-500/40"
                data-testid="autoreply-issues"
              >
                {issues.map((i) => (
                  <p key={i} className="flex items-center gap-1">
                    <TriangleAlert className="h-3.5 w-3.5 shrink-0" aria-hidden="true" /> {i}
                  </p>
                ))}
              </div>
            )}
          </div>
        )}
      </div>
    </section>
  );
}

function OffboardSummaryEmailCard({
  body,
  executedByName,
  employeeDepartment,
  employeeOffice,
  steps,
  ready,
  portalEmbedded = false,
}: {
  body: OffboardWebhookBody;
  executedByName: string;
  employeeDepartment: string;
  employeeOffice: string;
  steps?: ExecStep[];
  ready: boolean;
  portalEmbedded?: boolean;
}) {
  const [expanded, setExpanded] = useState(true);
  const dqHtml = useMemo(
    () => buildDqOffboardingEmailHtml(body, executedByName, steps),
    [body, executedByName, steps],
  );

  return (
    <section
      className="overflow-hidden rounded-lg border border-[#FC8473]/40 bg-white shadow-sm"
      data-testid="live-summary-email-preview"
    >
      <div className="flex items-center justify-between gap-2 bg-[#4C4256] px-4 py-2.5 text-white">
        <div className="flex min-w-0 items-center gap-2">
          <Mail className="h-4 w-4 shrink-0 text-[#A0DDCF]" aria-hidden="true" />
          <div className="min-w-0">
            <h3 className="truncate text-sm font-semibold">Live Summary &amp; Branded Email Preview</h3>
            <p className="text-[10.5px] text-[#A0DDCF]">Dynamic Quest Offboarding Checklist Preview</p>
          </div>
        </div>
        <div className="flex shrink-0 items-center gap-1.5">
          <span
            className={`rounded-full px-2 py-0.5 text-[10px] font-bold uppercase tracking-wide ${
              ready ? 'bg-[#327864] text-white' : 'bg-[#FC8473] text-white'
            }`}
          >
            {ready ? 'Ready' : 'Incomplete'}
          </span>
          <button
            type="button"
            onClick={() => setExpanded((e) => !e)}
            aria-expanded={expanded}
            aria-label={expanded ? 'Collapse email preview' : 'Expand email preview'}
            className="rounded-md p-1 text-white/75 hover:bg-white/10 hover:text-white"
          >
            <ChevronDown className={`h-4 w-4 transition ${expanded ? 'rotate-180' : ''}`} />
          </button>
        </div>
      </div>

      <div className="grid grid-cols-2 gap-2 border-b border-gray-100 bg-[#F8FAFC] px-4 py-2.5 text-[11px]">
        <div className="rounded-md border border-gray-200 bg-white px-2.5 py-1.5">
          <span className="block text-[10px] font-semibold uppercase text-gray-400">Employee</span>
          <span className="truncate block font-semibold text-[#4C4256]">
            {body.employeeDisplayName || 'Select employee in Q1'}
          </span>
        </div>
        <div className="rounded-md border border-gray-200 bg-white px-2.5 py-1.5">
          <span className="block text-[10px] font-semibold uppercase text-gray-400">Backup &amp; Scope</span>
          <span className="truncate block font-semibold text-[#4C4256]">
            {body.action === 'ConvertToShared' ? 'Retain Backup' : 'Remove Backup'} · {employeeDepartment || employeeOffice || 'Active'}
          </span>
        </div>
      </div>

      {expanded && (
        <div className="bg-[#F8FAFC] p-3">
          <div
            className={
              portalEmbedded
                ? 'overflow-hidden rounded-lg border border-gray-200 bg-white shadow-inner'
                : 'max-h-96 overflow-auto rounded-lg border border-gray-200 bg-white shadow-inner'
            }
            dangerouslySetInnerHTML={{ __html: dqHtml }}
          />
        </div>
      )}
    </section>
  );
}

/* ========================================================================== */
/*  M4 panels                                                                 */
/* ========================================================================== */

const STEP_META: Record<ExecStepStatus, { label: string; icon: ReactNode; row: string }> = {
  pending: { label: 'Pending', icon: <Circle className="h-4 w-4 text-gray-300" />, row: 'text-gray-500' },
  running: { label: 'Running', icon: <LoaderCircle className="h-4 w-4 animate-spin text-[#4C4256]" />, row: 'bg-[#4C4256]/5 text-[#1f1b24]' },
  success: { label: 'Success', icon: <CircleCheck className="h-4 w-4 text-[#327864]" />, row: 'text-[#1f1b24]' },
  warning: { label: 'Warning', icon: <TriangleAlert className="h-4 w-4 text-amber-600" />, row: 'bg-amber-50/70 text-amber-950' },
  skipped: { label: 'Skipped', icon: <CircleMinus className="h-4 w-4 text-gray-400" />, row: 'text-gray-500' },
  queued: { label: 'Queued', icon: <Clock className="h-4 w-4 text-sky-600" />, row: 'text-[#1f1b24]' },
  error: { label: 'Error', icon: <CircleX className="h-4 w-4 text-red-600" />, row: 'bg-red-50 text-red-900' },
};

function ExecutionTrackerCard({
  run,
  note,
  onRetry,
  onDismiss,
}: {
  run: ExecutionRun;
  note: string;
  onRetry?: () => void;
  onDismiss?: () => void;
}) {
  const [copied, setCopied] = useState<'idle' | 'ok' | 'fail'>('idle');
  useEffect(() => {
    if (copied === 'idle') return;
    const t = setTimeout(() => setCopied('idle'), 1800);
    return () => clearTimeout(t);
  }, [copied]);

  const finished = run.steps.filter((s) => s.status !== 'pending' && s.status !== 'running' && s.status !== 'queued').length;
  const pct = Math.round((finished / run.steps.length) * 100);
  const isLive = run.runMode === 'LiveWebhook';
  const phaseBadge =
    run.phase === 'running'
      ? { text: isLive ? 'Running on Keith-DC01…' : 'Running…', cls: 'bg-[#4C4256]/10 text-[#4C4256]' }
      : run.phase === 'failed'
        ? { text: 'Failed', cls: 'bg-red-100 text-red-700' }
        : run.steps.some((s) => s.status === 'queued')
          ? { text: 'Accepted', cls: 'bg-sky-100 text-sky-800' }
          : { text: 'Completed', cls: 'bg-[#327864]/15 text-[#327864]' };

  return (
    <section
      className="overflow-hidden rounded-lg border border-gray-200 bg-white shadow-sm"
      data-testid="exec-tracker"
      data-phase={run.phase}
    >
      <div className="flex items-center justify-between gap-2 border-b border-gray-100 px-4 py-2.5">
        <div className="flex min-w-0 items-center gap-2">
          <ListChecks className="h-4 w-4 shrink-0 text-[#4C4256]" aria-hidden="true" />
          <h3 className="truncate text-sm font-semibold text-[#4C4256]">Execution Tracker</h3>
          <span
            className={`shrink-0 rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide ${
              isLive ? 'bg-amber-100 text-amber-800' : 'bg-[#327864]/10 text-[#327864]'
            }`}
          >
            {isLive ? 'Live Webhook' : 'Dry-Run'}
          </span>
          <span className={`shrink-0 rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide ${phaseBadge.cls}`} data-testid="exec-phase">
            {phaseBadge.text}
          </span>
        </div>
        {onDismiss && run.phase !== 'running' && (
          <button type="button" onClick={onDismiss} aria-label="Dismiss execution tracker" className="rounded p-1 text-gray-400 hover:bg-gray-100 hover:text-gray-600">
            <X className="h-4 w-4" />
          </button>
        )}
      </div>

      <div className="px-4 pt-3">
        <p className="mb-1 flex items-center justify-between text-xs text-gray-600">
          <span>
            <span className="font-semibold text-[#1f1b24]">{run.body.employeeDisplayName}</span> ({run.body.employeeAlias})
          </span>
          <span data-testid="exec-progress-text">
            {finished}/{run.steps.length} steps · {pct}%
          </span>
        </p>
        <div
          role="progressbar"
          aria-label="Offboarding progress"
          aria-valuemin={0}
          aria-valuemax={100}
          aria-valuenow={pct}
          className="h-2 w-full overflow-hidden rounded-full bg-gray-100"
        >
          <div
            className={`h-full rounded-full transition-all duration-200 ${run.phase === 'failed' ? 'bg-red-500' : 'bg-[#327864]'}`}
            style={{ width: `${pct}%` }}
          />
        </div>
      </div>

      {run.live && (
        <div
          data-testid="live-status"
          data-state={run.live.state}
          className={`mx-4 mt-3 rounded-md border px-3 py-2 text-xs ${
            run.live.state === 'error'
              ? 'border-red-300 bg-red-50 text-red-800'
              : run.live.state === 'accepted'
                ? 'border-[#327864]/30 bg-[#327864]/5 text-[#24584a]'
                : 'border-sky-200 bg-sky-50 text-sky-800'
          }`}
        >
          <p className="flex items-center gap-1.5 font-semibold">
            {run.live.state === 'sending' ? (
              <LoaderCircle className="h-3.5 w-3.5 animate-spin" aria-hidden="true" />
            ) : run.live.state === 'error' ? (
              <CircleX className="h-3.5 w-3.5" aria-hidden="true" />
            ) : (
              <Send className="h-3.5 w-3.5" aria-hidden="true" />
            )}
            {run.live.message}
          </p>
          <p className="mt-0.5 break-all opacity-80">
            POST {redactWebhookUrl(run.live.url)}
            {run.live.httpStatus ? ` → HTTP ${run.live.httpStatus}` : ''}
          </p>
          {run.live.state === 'error' && run.live.responseSnippet && (
            <pre className="mt-1 max-h-24 overflow-auto whitespace-pre-wrap break-words rounded bg-white/70 p-1.5 font-mono text-[10.5px]">
              {run.live.responseSnippet}
            </pre>
          )}
          {run.live.state === 'error' && onRetry && (
            <button
              type="button"
              onClick={onRetry}
              className="mt-1.5 inline-flex items-center gap-1 rounded-md bg-red-600 px-2.5 py-1 text-[11px] font-semibold text-white hover:bg-red-700"
            >
              <RotateCcw className="h-3 w-3" aria-hidden="true" /> Retry Webhook
            </button>
          )}
        </div>
      )}

      <ol className="space-y-0.5 px-2 py-3">
        {run.steps.map((s) => {
          const meta = STEP_META[s.status];
          const done = s.status !== 'pending' && s.status !== 'running';
          return (
            <li
              key={s.n}
              data-testid={`exec-step-${s.n}`}
              data-status={s.status}
              className={`flex items-start gap-2 rounded-md px-2 py-1.5 transition ${meta.row}`}
            >
              <span className="mt-0.5 shrink-0" aria-label={meta.label}>
                {meta.icon}
              </span>
              <div className="min-w-0 flex-1">
                <p className="flex items-center justify-between gap-2 text-[13px] font-medium">
                  <span>
                    {s.n}) {s.title}
                  </span>
                  <span className="shrink-0 text-[10px] font-semibold uppercase tracking-wide opacity-70">
                    {meta.label}
                    {s.at && done ? ` · ${fmtClock(s.at)}` : ''}
                  </span>
                </p>
                <p className="text-[11.5px] leading-snug opacity-80">{done || s.status === 'running' ? s.result || s.description : s.description}</p>
              </div>
            </li>
          );
        })}
      </ol>

      {run.live?.lines && run.live.lines.length > 0 && (
        <div className="border-t border-gray-100 px-4 py-2.5">
          <p className="mb-1 flex items-center justify-between text-[11px] font-semibold uppercase tracking-wide text-[#4C4256]/80">
            <span>Keith-DC01 Live Execution Stream ({run.live.lines.length} lines)</span>
            {run.live.updatedAt && <span className="font-normal text-gray-400">Updated {fmtClock(run.live.updatedAt)}</span>}
          </p>
          <pre
            className="max-h-44 overflow-auto whitespace-pre-wrap break-words rounded-md bg-[#161616] px-3 py-2 font-mono text-[10.5px] leading-relaxed text-[#9cdcfe]"
            data-testid="live-job-lines"
          >
            {run.live.lines.join('\n')}
          </pre>
        </div>
      )}

      {run.phase !== 'running' && note && (
        <div className="border-t border-gray-100 px-4 py-3">
          <div className="mb-1.5 flex items-center justify-between gap-2">
            <p className="text-xs font-semibold uppercase tracking-wide text-[#4C4256]/80">Audit Log</p>
            <button
              type="button"
              onClick={async () => setCopied((await copyText(note)) ? 'ok' : 'fail')}
              className="inline-flex items-center gap-1 rounded-md bg-[#4C4256] px-2.5 py-1 text-xs font-semibold text-white hover:bg-[#3d3546]"
            >
              {copied === 'ok' ? <Check className="h-3.5 w-3.5" /> : <ClipboardCopy className="h-3.5 w-3.5" />}
              {copied === 'ok' ? 'Copied!' : copied === 'fail' ? 'Copy failed' : 'Copy Ticket Time-Entry Note'}
            </button>
          </div>
          <pre
            className="max-h-72 overflow-auto whitespace-pre-wrap break-words rounded-md bg-[#1e1e1e] px-3 py-2 font-mono text-[11px] leading-relaxed text-gray-200"
            data-testid="audit-log"
          >
            {note}
          </pre>
        </div>
      )}
    </section>
  );
}

const JOB_STATUS_CLS: Record<KeithJobStatus, string> = {
  'Scheduled (Local Dry-Run)': 'bg-sky-100 text-sky-800',
  'Sending to Keith-DC01': 'bg-[#4C4256]/10 text-[#4C4256]',
  'Scheduled on Keith-DC01': 'bg-indigo-100 text-indigo-800',
  'Cancelling on Keith-DC01': 'bg-[#4C4256]/10 text-[#4C4256]',
  'Cancelled on Keith-DC01': 'bg-gray-200 text-gray-700',
  'Schedule Failed': 'bg-red-100 text-red-700',
  Running: 'bg-[#4C4256]/10 text-[#4C4256]',
  Completed: 'bg-[#327864]/15 text-[#327864]',
  Failed: 'bg-red-100 text-red-700',
};

function JobsQueueCard({
  jobs,
  busy,
  now,
  onRunNow,
  onCancel,
  onRetrySchedule,
  onCancelOnDc01,
  onClearHistory,
}: {
  jobs: KeithOffboardJob[];
  busy: boolean;
  now: number;
  onRunNow: (job: KeithOffboardJob) => void;
  onCancel: (job: KeithOffboardJob) => void;
  onRetrySchedule: (job: KeithOffboardJob) => void;
  onCancelOnDc01: (job: KeithOffboardJob) => void;
  onClearHistory: () => void;
}) {
  const historyCount = jobs.filter((j) => !isPendingJob(j)).length;
  return (
    <section className="rounded-lg border border-gray-200 bg-white shadow-sm" data-testid="jobs-queue">
      <div className="flex items-center justify-between gap-2 border-b border-gray-100 px-4 py-2.5">
        <div className="flex items-center gap-2">
          <History className="h-4 w-4 text-[#4C4256]" aria-hidden="true" />
          <h3 className="text-sm font-semibold text-[#4C4256]">Scheduled &amp; Recent Jobs</h3>
          <span className="rounded-full bg-gray-100 px-2 py-0.5 text-[10px] font-semibold text-gray-600">{jobs.length}</span>
        </div>
        {historyCount > 0 && (
          <button
            type="button"
            onClick={onClearHistory}
            disabled={busy}
            className="inline-flex items-center gap-1 rounded px-2 py-1 text-[11px] text-gray-500 hover:bg-gray-100 hover:text-gray-700 disabled:opacity-50"
          >
            <Eraser className="h-3 w-3" aria-hidden="true" /> Clear history
          </button>
        )}
      </div>
      {jobs.length === 0 ? (
        <p className="px-4 py-4 text-center text-xs text-gray-500">No scheduled or recent offboarding jobs.</p>
      ) : (
        <div className="overflow-x-auto">
          <table className="w-full text-left text-xs">
            <thead className="bg-gray-50 text-[10px] uppercase tracking-wide text-gray-500">
              <tr>
                <th className="px-3 py-2 font-semibold">Employee</th>
                <th className="px-3 py-2 font-semibold">Action</th>
                <th className="px-3 py-2 font-semibold">Scheduled Time</th>
                <th className="px-3 py-2 font-semibold">Submitter</th>
                <th className="px-3 py-2 font-semibold">Status</th>
                <th className="px-3 py-2 text-right font-semibold">
                  <span className="sr-only">Actions</span>
                </th>
              </tr>
            </thead>
            <tbody className="divide-y divide-gray-100">
              {jobs.map((j) => {
                const b = j.body;
                const scheduled = b.executionMode === 'Scheduled' && !!b.scheduledTime;
                const timePassed = scheduled && new Date(b.scheduledTime).getTime() <= now;
                const due = j.status === 'Scheduled (Local Dry-Run)' && timePassed;
                return (
                  <tr key={j.id} data-testid="job-row" data-job-id={j.id} data-status={j.status} className="align-top">
                    <td className="px-3 py-2">
                      <p className="font-medium text-[#1f1b24]">{b.employeeDisplayName}</p>
                      <p className="text-[11px] text-gray-500">{b.employeeAlias}</p>
                    </td>
                    <td className="px-3 py-2">
                      {b.action === 'ConvertToShared' ? (
                        <span className="inline-flex items-center gap-1 text-[#327864]">
                          <Archive className="h-3.5 w-3.5" aria-hidden="true" /> Convert to Shared
                        </span>
                      ) : (
                        <span className="inline-flex items-center gap-1 text-amber-700">
                          <Trash2 className="h-3.5 w-3.5" aria-hidden="true" /> Delete Mailbox
                        </span>
                      )}
                    </td>
                    <td className="px-3 py-2 text-[#1f1b24]">
                      {scheduled ? formatScheduled(b.scheduledTime) : 'Immediate'}
                      {j.completedAt && <p className="text-[11px] text-gray-500">Ran {formatScheduled(j.completedAt)}</p>}
                    </td>
                    <td className="px-3 py-2 text-gray-600">{b.submittedBy}</td>
                    <td className="px-3 py-2">
                      <span
                        className={`inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[10px] font-semibold uppercase tracking-wide ${JOB_STATUS_CLS[j.status]}`}
                        data-testid="job-status"
                      >
                        {(j.status === 'Sending to Keith-DC01' || j.status === 'Cancelling on Keith-DC01') && (
                          <LoaderCircle className="h-3 w-3 animate-spin" aria-hidden="true" />
                        )}
                        {j.status === 'Cancelling on Keith-DC01' ? 'Cancelling on Keith-DC01...' : j.status}
                      </span>
                      {due && <span className="ml-1 rounded-full bg-amber-100 px-1.5 py-0.5 text-[10px] font-semibold text-amber-800">Due</span>}
                      <p className="mt-0.5 text-[10px] text-gray-400">{j.runMode === 'LiveWebhook' ? 'Live webhook' : 'Dry-Run'}</p>
                      {j.resultSummary && (j.status === 'Failed' || j.status === 'Schedule Failed') && (
                        <p className="mt-0.5 text-[10px] text-red-600" data-testid="job-error">{j.resultSummary}</p>
                      )}
                      {j.resultSummary && (j.status === 'Scheduled on Keith-DC01' || j.status === 'Cancelled on Keith-DC01') && (
                        <p className="mt-0.5 text-[10px] text-indigo-700">{j.resultSummary}</p>
                      )}
                      {j.cancelError && j.status === 'Scheduled on Keith-DC01' && (
                        <p className="mt-0.5 text-[10px] text-red-600" data-testid="job-cancel-error">Cancel failed: {j.cancelError}</p>
                      )}
                    </td>
                    <td className="whitespace-nowrap px-3 py-2 text-right">
                      {j.status === 'Scheduled (Local Dry-Run)' && (
                        <div className="inline-flex gap-1">
                          <button
                            type="button"
                            onClick={() => onRunNow(j)}
                            disabled={busy}
                            className="inline-flex items-center gap-1 rounded-md bg-[#327864] px-2 py-1 text-[11px] font-semibold text-white hover:bg-[#2a6654] disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <Play className="h-3 w-3" aria-hidden="true" /> Run Now
                          </button>
                          <button
                            type="button"
                            onClick={() => onCancel(j)}
                            disabled={busy}
                            className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-1 text-[11px] font-medium text-[#4C4256] hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <X className="h-3 w-3" aria-hidden="true" /> Cancel
                          </button>
                        </div>
                      )}
                      {j.status === 'Schedule Failed' && (
                        <div className="inline-flex gap-1">
                          <button
                            type="button"
                            onClick={() => onRetrySchedule(j)}
                            disabled={busy || timePassed}
                            title={timePassed ? 'The scheduled time has passed — use Run Now instead.' : 'Re-send the schedule to Keith-DC01'}
                            className="inline-flex items-center gap-1 rounded-md bg-red-600 px-2 py-1 text-[11px] font-semibold text-white hover:bg-red-700 disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <RotateCcw className="h-3 w-3" aria-hidden="true" /> Retry
                          </button>
                          <button
                            type="button"
                            onClick={() => onRunNow(j)}
                            disabled={busy}
                            className="inline-flex items-center gap-1 rounded-md bg-[#327864] px-2 py-1 text-[11px] font-semibold text-white hover:bg-[#2a6654] disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <Play className="h-3 w-3" aria-hidden="true" /> Run Now
                          </button>
                          <button
                            type="button"
                            onClick={() => onCancel(j)}
                            disabled={busy}
                            className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-1 text-[11px] font-medium text-[#4C4256] hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <X className="h-3 w-3" aria-hidden="true" /> Cancel
                          </button>
                        </div>
                      )}
                      {j.status === 'Scheduled on Keith-DC01' && (
                        <div className="inline-flex gap-1">
                          <button
                            type="button"
                            onClick={() => onCancelOnDc01(j)}
                            disabled={busy}
                            title="Unregister the Windows Scheduled Task on Keith-DC01"
                            className="inline-flex items-center gap-1 rounded-md bg-red-600 px-2 py-1 text-[11px] font-semibold text-white hover:bg-red-700 disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <CircleX className="h-3 w-3" aria-hidden="true" /> {j.cancelError ? 'Retry Cancel on Keith-DC01' : 'Cancel on Keith-DC01'}
                          </button>
                          <button
                            type="button"
                            onClick={() => onCancel(j)}
                            disabled={busy}
                            title="Removes this entry from the list only. The Windows Scheduled Task on Keith-DC01 stays registered."
                            className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-1 text-[11px] font-medium text-[#4C4256] hover:bg-gray-50 disabled:cursor-not-allowed disabled:opacity-50"
                          >
                            <X className="h-3 w-3" aria-hidden="true" /> Remove from list
                          </button>
                        </div>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}
      <p className="border-t border-gray-100 px-4 py-1.5 text-[10.5px] text-gray-400">
        Stored in this browser (localStorage). Dry-Run schedules run when you click Run Now; Live schedules are executed by
        a Windows Scheduled Task on Keith-DC01.
      </p>
    </section>
  );
}

/** Inline safety confirmation shown before any Live webhook POST. */
interface LiveConfirmRequest {
  employeeName: string;
  detail: string;
  onConfirm: () => void;
  /** Defaults to "Confirm Live Execution for {employeeName} on Keith-DC01?" */
  title?: string;
  /** Defaults to "Confirm & Send to Keith-DC01". */
  confirmLabel?: string;
  /** Defaults to "Cancel". */
  dismissLabel?: string;
}

function LiveConfirmBar({ request, onConfirm, onCancel }: { request: LiveConfirmRequest; onConfirm: () => void; onCancel: () => void }) {
  const titleId = useId();
  const cancelRef = useRef<HTMLButtonElement>(null);
  // Focus the safe choice (dismiss) so a stray Enter never fires a production change.
  useEffect(() => cancelRef.current?.focus(), []);
  return (
    <div
      role="alertdialog"
      aria-labelledby={titleId}
      data-testid="live-confirm"
      className="flex shrink-0 flex-col gap-2 border-t-2 border-amber-400 bg-amber-50 px-6 py-3 sm:flex-row sm:items-center sm:justify-between"
    >
      <div className="flex min-w-0 items-start gap-2">
        <TriangleAlert className="mt-0.5 h-5 w-5 shrink-0 text-amber-600" aria-hidden="true" />
        <div className="min-w-0">
          <p id={titleId} className="text-sm font-semibold text-amber-900">
            {request.title ?? `Confirm Live Execution for ${request.employeeName} on Keith-DC01?`}
          </p>
          <p className="text-xs text-amber-800">{request.detail}</p>
        </div>
      </div>
      <div className="flex shrink-0 items-center justify-end gap-2">
        <button
          ref={cancelRef}
          type="button"
          onClick={onCancel}
          className="rounded-md border border-amber-300 bg-white px-3 py-1.5 text-sm font-medium text-amber-900 hover:bg-amber-100 focus:outline-none focus-visible:ring-2 focus-visible:ring-amber-400"
        >
          {request.dismissLabel ?? 'Cancel'}
        </button>
        <button
          type="button"
          onClick={onConfirm}
          className="inline-flex items-center gap-1.5 rounded-md bg-amber-600 px-3 py-1.5 text-sm font-semibold text-white hover:bg-amber-700 focus:outline-none focus-visible:ring-2 focus-visible:ring-amber-500 focus-visible:ring-offset-2"
        >
          <Send className="h-4 w-4" aria-hidden="true" /> {request.confirmLabel ?? 'Confirm & Send to Keith-DC01'}
        </button>
      </div>
    </div>
  );
}

/* ========================================================================== */
/*  Component                                                                 */
/* ========================================================================== */

export interface KeithOffboardModalProps {
  /** Controls visibility of the modal (ignored when `inline` is true). */
  isOpen?: boolean;
  /**
   * Invoked when the user dismisses the modal (X button, Cancel, backdrop, Esc).
   * Optional in `inline` mode — when omitted there, the X/Cancel controls are hidden.
   */
  onClose?: () => void;
  /**
   * Render the offboarding interface directly in the page/tab (no trigger button,
   * no backdrop overlay, no scroll lock). Default false = modal behavior.
   */
  inline?: boolean;
  /** When true, integrates seamlessly inside the KEITH People & Access Portal Offboard tab. */
  portalEmbedded?: boolean;
  /** Optional directory override; defaults to FALLBACK_KEITH_USERS. */
  usersList?: EntraUser[];
  /** Optional initial submitter; defaults to the first entry in KEITH_SUBMITTERS. */
  defaultSubmitter?: string;
  /** Authenticated IT Admin email from Entra MSAL SSO. */
  authenticatedEmail?: string;
  /** Authenticated IT Admin display name from Entra MSAL SSO. */
  authenticatedName?: string;
  /** Optional initial run mode; defaults to 'DryRun' for safety. */
  defaultRunMode?: OffboardRunMode;
  /** Optional controlled run mode synced with the portal top context bar. */
  runMode?: OffboardRunMode;
  /** Optional callback when run mode changes inside the component. */
  onChangeRunMode?: (mode: OffboardRunMode) => void;
  /** Optional callback to record completed or simulated offboardings in the unified ledger. */
  onRecordSubmission?: (record: PortalSubmissionRecord) => void;
  /** Optional callback fired once a Live offboarding job finishes to refresh cached portal options (without ?refresh=1). */
  onLiveJobFinished?: () => void;
  /**
   * Optional Gemini API key for AI Quick-Fill. Defaults to
   * `import.meta.env.VITE_GEMINI_API_KEY`; when empty the local parser is used.
   */
  geminiApiKey?: string;
  /**
   * Optional offboarding endpoint URL for Live mode. Defaults to `/api/offboard`.
   */
  webhookUrl?: string;
}

/**
 * Public entry point. The dialog body is only mounted while open, so every
 * time the modal is opened the form starts from a clean slate (prevents a
 * previous employee selection from lingering into a new offboarding).
 * "Start New Offboarding" remounts the dialog the same way, keeping the
 * current submitter and execution target.
 */
export default function KeithOffboardModal({ isOpen = false, inline = false, defaultSubmitter, defaultRunMode, ...rest }: KeithOffboardModalProps) {
  const visible = inline || isOpen;
  const [session, setSession] = useState<{ key: number; submitter?: string; runMode?: OffboardRunMode }>({ key: 0 });
  // Closing the modal drops any carried-over submitter/run mode (reopening always starts in the defaults).
  useEffect(() => {
    if (!visible) setSession((s) => (s.submitter || s.runMode ? { key: s.key + 1 } : s));
  }, [visible]);
  if (!visible) return null;
  return (
    <OffboardDialog
      key={session.key}
      {...rest}
      inline={inline}
      defaultSubmitter={session.submitter ?? defaultSubmitter}
      defaultRunMode={session.runMode ?? defaultRunMode}
      onReset={(submitter, runMode) => setSession((s) => ({ key: s.key + 1, submitter, runMode }))}
    />
  );
}

function OffboardDialog({
  onClose,
  onReset,
  inline = false,
  portalEmbedded = false,
  usersList = FALLBACK_KEITH_USERS,
  defaultSubmitter = KEITH_SUBMITTERS[0],
  authenticatedEmail,
  authenticatedName,
  defaultRunMode = 'DryRun',
  runMode: controlledRunMode,
  onChangeRunMode,
  onRecordSubmission,
  onLiveJobFinished,
  geminiApiKey,
  webhookUrl,
}: Omit<KeithOffboardModalProps, 'isOpen'> & { onReset: (submitter: string, runMode: OffboardRunMode) => void }) {
  const titleId = useId();
  const employeeInputId = useId();
  const scheduleInputId = useId();
  const forwardInputId = useId();
  const contactInputId = useId();
  const customMsgId = useId();

  const env = useMemo(() => readViteEnv(), []);
  const resolvedGeminiKey = (geminiApiKey ?? env.geminiKey).trim();
  const resolvedWebhookUrl = resolveOffboardWebhookUrl(webhookUrl, env.webhookUrl);
  const directAzureUrl = resolveDirectAzureWebhookUrl(webhookUrl, env.webhookUrl);
  const canClose = !!onClose && !portalEmbedded;

  /* ---- Shell state (M1) & Live Directory (M4.4) ---- */
  const submittedBy = (authenticatedEmail ?? defaultSubmitter).trim() || KEITH_SUBMITTERS[0];
  const executorDisplayName = authenticatedName?.trim() || submittedBy;
  const [internalRunMode, setInternalRunMode] = useState<OffboardRunMode>(controlledRunMode ?? defaultRunMode);
  const runMode: OffboardRunMode = controlledRunMode ?? internalRunMode;
  const setRunMode = (next: OffboardRunMode) => {
    setInternalRunMode(next);
    onChangeRunMode?.(next);
  };
  const [guardrailsExpanded, setGuardrailsExpanded] = useState(false);
  const [directory, setDirectory] = useState<EntraUser[]>(usersList);
  const [directorySyncing, setDirectorySyncing] = useState(false);

  // Sync prop overrides if caller supplies a custom usersList.
  useEffect(() => {
    setDirectory(usersList);
  }, [usersList]);

  // Fetch the live AD/Entra directory from Keith-DC01 on mount.
  useEffect(() => {
    let active = true;
    setDirectorySyncing(true);
    fetchKeithDirectory(false)
      .then(({ users }) => {
        if (active) setDirectory(users);
      })
      .catch(() => {
        /* Keep existing/fallback directory when both endpoints are unreachable */
      })
      .finally(() => {
        if (active) setDirectorySyncing(false);
      });
    return () => {
      active = false;
    };
  }, []);

  const syncAdDirectory = async () => {
    if (directorySyncing) return;
    setDirectorySyncing(true);
    try {
      const { users } = await fetchKeithDirectory(true);
      setDirectory(users);
      setNotice({ tone: 'success', text: `Synced ${users.length} users from live AD/Entra directory.` });
    } catch (err) {
      const reason = err instanceof Error ? err.message : String(err);
      setNotice({ tone: 'error', text: `Could not sync AD directory from Keith-DC01 (${reason}).` });
    } finally {
      setDirectorySyncing(false);
    }
  };

  /* ---- Form state (M2) ------------------------------------------------- */
  // Q1
  const [employeeAlias, setEmployeeAlias] = useState('');
  // Q2
  const [executionMode, setExecutionMode] = useState<OffboardPayload['executionMode']>('Immediate');
  const [scheduledTime, setScheduledTime] = useState('');
  // Q3
  const [action, setAction] = useState<OffboardPayload['action']>('ConvertToShared');
  // Q4
  const [grantDelegates, setGrantDelegates] = useState(false);
  const [delegateAliases, setDelegateAliases] = useState<string[]>([]);
  const [forwardEnabled, setForwardEnabled] = useState(false);
  const [forwardToAlias, setForwardToAlias] = useState('');
  // Q5
  const [setAutoReply, setSetAutoReply] = useState(false);
  const [manualContactAlias, setManualContactAlias] = useState('');
  const [contactOverridden, setContactOverridden] = useState(false);
  const [useCustomAutoReply, setUseCustomAutoReply] = useState(false);
  const [customAutoReply, setCustomAutoReply] = useState('');

  /* ---- Execution state (M4 + Live 9-Stage Panel) ----------------------- */
  const [jobs, setJobs] = useState<KeithOffboardJob[]>(() => loadJobs());
  const [run, setRun] = useState<ExecutionRun | null>(null);
  const [liveOffboardJob, setLiveOffboardJob] = useState<PersistedLiveOffboardJob | null>(() =>
    loadPersistedLiveOffboardJob(),
  );
  const [liveOffboardPollError, setLiveOffboardPollError] = useState<string | null>(null);
  const [formCompleted, setFormCompleted] = useState(false);
  const [notice, setNotice] = useState<{ tone: 'success' | 'info' | 'error'; text: string } | null>(null);
  const runTokenRef = useRef(0);
  const previewColRef = useRef<HTMLElement>(null);
  const liveOffboardPanelRef = useRef<HTMLDivElement>(null);
  const queueRef = useRef<HTMLDivElement>(null);
  const finishedNotifiedRef = useRef<string | null>(null);
  const isRunning = run?.phase === 'running' || liveOffboardJob?.state === 'Running';
  const formLocked = isRunning || formCompleted;
  const isRunningRef = useRef(false);
  isRunningRef.current = isRunning;

  const triggerPostOffboardCachedRefresh = (jobKey: string) => {
    if (finishedNotifiedRef.current === jobKey) return;
    finishedNotifiedRef.current = jobKey;
    if (onLiveJobFinished) {
      onLiveJobFinished();
    } else {
      // Standalone fallback: refresh cached /api/onboard-options WITHOUT ?refresh=1
      fetch('/api/onboard-options', { method: 'GET', headers: { Accept: 'application/json' }, cache: 'no-store' }).catch(
        () => {},
      );
    }
  };

  const applyLiveJobSnapshot = (
    prev: PersistedLiveOffboardJob,
    jobStatus: KeithDc01JobStatusResponse,
  ): PersistedLiveOffboardJob => {
    const built = buildLiveOffboardSteps(jobStatus, prev.steps);
    const next: PersistedLiveOffboardJob = {
      ...prev,
      employeeDisplayName: jobStatus.employeeDisplayName || prev.employeeDisplayName,
      employeeEmail: jobStatus.employeeEmail || prev.employeeEmail,
      state: built.state,
      currentStage: built.currentStage,
      startedAt: jobStatus.startedAt || prev.startedAt,
      updatedAt: jobStatus.updatedAt || new Date().toISOString(),
      completedAt:
        built.state === 'Running'
          ? null
          : jobStatus.completedAt || jobStatus.updatedAt || prev.completedAt || new Date().toISOString(),
      dqEmailSent: jobStatus.dqEmailSent ?? prev.dqEmailSent,
      dqTicketText: jobStatus.dqTicketText || prev.dqTicketText,
      error: jobStatus.error ?? (built.state === 'Failed' ? prev.error : null),
      steps: built.steps,
      lines: jobStatus.lines && jobStatus.lines.length > 0 ? jobStatus.lines : prev.lines,
    };
    savePersistedLiveOffboardJob(next);
    return next;
  };

  const checkLiveOffboardNow = async () => {
    if (!liveOffboardJob?.remoteJobId) return;
    const jobStatus = await fetchKeithJobStatus(liveOffboardJob.remoteJobId);
    if (!jobStatus) {
      setLiveOffboardPollError('Keith-DC01 did not respond to /api/job-status.');
      return;
    }
    setLiveOffboardPollError(null);
    const updated = applyLiveJobSnapshot(liveOffboardJob, jobStatus);
    setLiveOffboardJob(updated);
    if (updated.state !== 'Running') {
      triggerPostOffboardCachedRefresh(`${updated.remoteJobId}:${updated.state}`);
    }
  };

  // Persist active live job & auto-resume 3s polling if restored from localStorage without an active executeRun loop
  useEffect(() => {
    if (!liveOffboardJob || liveOffboardJob.state !== 'Running' || run?.phase === 'running') return;
    let cancelled = false;
    const jobIdToPoll = liveOffboardJob.remoteJobId;

    const pollOnce = async () => {
      const jobStatus = await fetchKeithJobStatus(jobIdToPoll);
      if (cancelled) return;
      if (!jobStatus) {
        setLiveOffboardPollError('Temporary connection hiccup polling /api/job-status.');
        return;
      }
      setLiveOffboardPollError(null);
      setLiveOffboardJob((cur) => {
        if (!cur || cur.remoteJobId !== jobIdToPoll) return cur;
        const next = applyLiveJobSnapshot(cur, jobStatus);
        if (next.state !== 'Running') {
          triggerPostOffboardCachedRefresh(`${next.remoteJobId}:${next.state}`);
        }
        return next;
      });
    };

    void pollOnce();
    const id = setInterval(() => void pollOnce(), LIVE_POLL_INTERVAL_MS);
    return () => {
      cancelled = true;
      clearInterval(id);
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [liveOffboardJob?.remoteJobId, liveOffboardJob?.state, run?.phase]);

  /* ---- Live safety confirmation (M4.1) --------------------------------- */
  const [liveConfirm, setLiveConfirm] = useState<LiveConfirmRequest | null>(null);
  const liveConfirmRef = useRef<LiveConfirmRequest | null>(null);
  liveConfirmRef.current = liveConfirm;
  /** Every Live webhook POST goes through this gate. */
  const requestLiveConfirm = (req: LiveConfirmRequest) => {
    setNotice(null);
    setLiveConfirm(req);
  };
  const confirmLive = () => {
    const req = liveConfirmRef.current;
    setLiveConfirm(null);
    req?.onConfirm();
  };

  useEffect(() => saveJobs(jobs), [jobs]);
  // Invalidate any in-flight run when the dialog unmounts.
  useEffect(() => () => void runTokenRef.current++, []);

  // Clock used for "scheduled time must be in the future" + datetime `min`; refreshed periodically.
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 15_000);
    return () => clearInterval(id);
  }, []);

  /** Closing is blocked while an execution is in flight. */
  const requestClose = () => {
    if (!isRunningRef.current) onClose?.();
  };

  // Escape: dismiss a pending Live confirmation first; otherwise close (unless a child,
  // e.g. an open combobox, handled it, or an execution is in flight). Modal mode also
  // locks background scroll; inline mode leaves the host page alone.
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key !== 'Escape' || e.defaultPrevented) return;
      if (liveConfirmRef.current) {
        setLiveConfirm(null);
        return;
      }
      if (!inline && !isRunningRef.current) onClose?.();
    };
    window.addEventListener('keydown', onKeyDown);
    if (inline) return () => window.removeEventListener('keydown', onKeyDown);
    const prevOverflow = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      document.body.style.overflow = prevOverflow;
    };
  }, [onClose, inline]);

  /* ---- Derived data ---------------------------------------------------- */
  const usersByAlias = useMemo(() => new Map(directory.map((u) => [u.alias, u])), [directory]);
  const employee = employeeAlias ? usersByAlias.get(employeeAlias) : undefined;
  const otherUsers = useMemo(() => directory.filter((u) => u.alias !== employeeAlias), [directory, employeeAlias]);
  const isShared = action === 'ConvertToShared';
  const isLive = runMode === 'LiveWebhook';

  // Smart default for the auto-reply contact: forwarding recipient (if enabled),
  // otherwise the first delegate. A manual selection overrides this until cleared.
  const suggestedContactAlias =
    forwardEnabled && forwardToAlias ? forwardToAlias : grantDelegates && delegateAliases[0] ? delegateAliases[0] : '';
  const suggestedContactSource =
    forwardEnabled && forwardToAlias ? 'forwarding recipient' : grantDelegates && delegateAliases[0] ? 'first delegate' : '';
  const replyContactAlias = contactOverridden ? manualContactAlias : suggestedContactAlias;
  const replyContact = replyContactAlias ? usersByAlias.get(replyContactAlias) : undefined;

  const payload: OffboardPayload = useMemo(() => {
    const autoReplyOn = isShared && setAutoReply;
    const contact = autoReplyOn ? replyContact : undefined;
    const customOn = autoReplyOn && useCustomAutoReply;
    return {
      employeeAlias: employee?.alias ?? '',
      employeeDisplayName: employee?.displayName ?? '',
      action,
      m365BackupAction: isShared ? 'Retain' : 'Remove',
      forwardToAlias: isShared && forwardEnabled ? forwardToAlias : '',
      delegateAliases: isShared && grantDelegates ? delegateAliases : [],
      setAutoReply: autoReplyOn,
      replyContactAlias: contact?.alias ?? '',
      replyContactName: contact?.displayName ?? '',
      replyContactTitle: contact?.jobTitle ?? '',
      replyContactEmail: contact?.mail ?? '',
      useCustomAutoReply: customOn,
      customAutoReply: customOn ? customAutoReply.trim() : '',
      executionMode,
      scheduledTime: executionMode === 'Scheduled' ? scheduledTime : '',
      submittedBy,
    };
  }, [
    employee,
    action,
    isShared,
    forwardEnabled,
    forwardToAlias,
    grantDelegates,
    delegateAliases,
    setAutoReply,
    replyContact,
    useCustomAutoReply,
    customAutoReply,
    executionMode,
    scheduledTime,
    submittedBy,
  ]);

  const webhookBody = useMemo(() => buildOffboardWebhookBody(payload), [payload]);
  const autoReplyMissing = useMemo(() => getAutoReplyMissingInputs(payload), [payload]);
  const autoReplyIssues = useMemo(
    () =>
      webhookBody.autoReplyHtmlPreview
        ? verifyAutoReplyHtml(
            webhookBody.autoReplyHtmlPreview,
            payload.useCustomAutoReply ? undefined : { empName: payload.employeeDisplayName, contactName: payload.replyContactName },
          )
        : [],
    [webhookBody, payload],
  );

  const blockers = useMemo(
    () => validateOffboardPayload(payload, { grantDelegates, forwardEnabled }, now),
    [payload, grantDelegates, forwardEnabled, now],
  );
  const canSubmit = blockers.length === 0;

  // Any form edit clears a stale footer notice (so validation helper text is visible again)
  // and discards a pending Live confirmation that was built from the previous answers.
  useEffect(() => {
    setNotice(null);
    setLiveConfirm(null);
  }, [payload]);
  // Switching the execution target also invalidates a pending Live confirmation.
  useEffect(() => setLiveConfirm(null), [runMode]);

  // Field-level helper states
  const scheduleMissing = executionMode === 'Scheduled' && !scheduledTime;
  const schedulePast =
    executionMode === 'Scheduled' && !!scheduledTime && !(new Date(scheduledTime).getTime() > now);
  const delegatesMissing = isShared && grantDelegates && delegateAliases.length === 0;
  const forwardMissing = isShared && forwardEnabled && !forwardToAlias.trim();
  const contactMissing = isShared && setAutoReply && !useCustomAutoReply && !replyContactAlias.trim();
  const customMissing = isShared && setAutoReply && useCustomAutoReply && !customAutoReply.trim();

  /* ---- Handlers -------------------------------------------------------- */

  /** Q1: select employee and scrub them from any Q4/Q5 selections. */
  const selectEmployee = (alias: string) => {
    setEmployeeAlias(alias);
    if (!alias) return;
    setDelegateAliases((prev) => prev.filter((a) => a !== alias));
    if (forwardToAlias === alias) setForwardToAlias('');
    if (manualContactAlias === alias) {
      setManualContactAlias('');
      setContactOverridden(false);
    }
  };

  /** Q3: switching to Delete resets and hides Q4/Q5 so contradictory inputs are impossible. */
  const selectAction = (next: OffboardPayload['action']) => {
    setAction(next);
    if (next === 'DeleteMailbox') {
      setGrantDelegates(false);
      setDelegateAliases([]);
      setForwardEnabled(false);
      setForwardToAlias('');
      setSetAutoReply(false);
      setManualContactAlias('');
      setContactOverridden(false);
      setUseCustomAutoReply(false);
      setCustomAutoReply('');
    }
  };

  /** AI Quick-Fill: replaces Q1–Q5 answers with the (already normalized) extraction result. */
  const applyQuickFill = (r: QuickFillResult) => {
    const shared = r.action === 'ConvertToShared';
    const delegates = shared ? r.delegateAliases.filter((a) => a !== r.employeeAlias) : [];
    const fwd = shared && r.forwardToAlias !== r.employeeAlias ? r.forwardToAlias : '';
    const autoReply = shared && r.setAutoReply;
    const contact = autoReply && r.replyContactAlias !== r.employeeAlias ? r.replyContactAlias : '';
    const suggestion = fwd || delegates[0] || '';

    setEmployeeAlias(r.employeeAlias);
    setExecutionMode(r.executionMode);
    setScheduledTime(r.executionMode === 'Scheduled' ? r.scheduledTime : '');
    setAction(r.action);
    setGrantDelegates(delegates.length > 0);
    setDelegateAliases(delegates);
    setForwardEnabled(!!fwd);
    setForwardToAlias(fwd);
    setSetAutoReply(autoReply);
    // Only mark the contact as a manual override when it differs from the smart default.
    if (contact && contact !== suggestion) {
      setManualContactAlias(contact);
      setContactOverridden(true);
    } else {
      setManualContactAlias('');
      setContactOverridden(false);
    }
    setUseCustomAutoReply(autoReply && r.useCustomAutoReply);
    setCustomAutoReply(autoReply && r.useCustomAutoReply ? r.customAutoReply : '');
  };

  /* ---- M4: execution engine -------------------------------------------- */

  const patchJob = (id: string, patch: Partial<KeithOffboardJob>) =>
    setJobs((js) => js.map((j) => (j.id === id ? { ...j, ...patch } : j)));

  const updateStep = (n: number, patch: Partial<ExecStep>) =>
    setRun((r) => (r ? { ...r, steps: r.steps.map((s) => (s.n === n ? { ...s, ...patch } : s)) } : r));

  const recordOffboardLedger = (
    input: { jobId: string; runMode: OffboardRunMode; body: OffboardWebhookBody },
    steps: ExecStep[],
    status: 'Completed' | 'Scheduled' | 'Failed',
    finishedAt: string,
  ) => {
    if (!onRecordSubmission) return;
    const emp = usersByAlias.get(input.body.employeeAlias);
    onRecordSubmission({
      handoffId: input.jobId,
      workflowType: 'Offboarding',
      isDryRun: input.runMode === 'DryRun',
      createdAt: finishedAt,
      updatedAt: finishedAt,
      completedAt: status === 'Completed' ? finishedAt : undefined,
      submittedByName: executorDisplayName,
      submittedByEmail: submittedBy,
      executedByName: executorDisplayName,
      executedByEmail: submittedBy,
      status,
      employeeName: input.body.employeeDisplayName,
      assignedEmail: emp?.mail || `${input.body.employeeAlias}@keithteam.com`,
      title: emp?.jobTitle || 'Employee',
      department: emp?.department || 'KEITH',
      location: emp?.isDirSynced ? 'AD & Entra Hybrid' : 'Cloud Only',
      dqEmailHtml: buildDqOffboardingEmailHtml(input.body, executorDisplayName, steps),
      executionLog: steps.map((s) => `${s.n}. ${s.title}: ${s.status.toUpperCase()} — ${s.result || s.description}`),
      offboardAction: input.body.action,
      offboardBackupAction: input.body.m365BackupAction,
      offboardAutoReplyHtml: input.body.autoReplyHtmlPreview,
      offboardDelegates: input.body.delegateAliases,
      offboardForwardTo: input.body.forwardToAlias,
    });
  };

  /** Runs one offboarding: simulated step-by-step (Dry-Run) or POSTed to Keith-DC01 (Live). */
  const executeRun = async (input: {
    jobId: string;
    source: ExecutionRun['source'];
    runMode: OffboardRunMode;
    body: OffboardWebhookBody;
    employeeIsDirSynced: boolean;
  }) => {
    const token = ++runTokenRef.current;
    const alive = () => runTokenRef.current === token;
    const plan = buildExecutionPlan(input.body, input.employeeIsDirSynced);
    const initial: ExecutionRun = {
      id: newId(),
      ...input,
      steps: plan.map((p) => ({ n: p.n, title: p.title, description: p.description, status: 'pending', result: '' })),
      phase: 'running',
      startedAt: new Date().toISOString(),
    };
    const name = input.body.employeeDisplayName;
    setNotice(null);
    patchJob(input.jobId, { status: 'Running', resultSummary: undefined });
    previewColRef.current?.scrollTo({ top: 0, behavior: 'smooth' });

    /* ---------- Dry-Run simulation ---------- */
    if (input.runMode === 'DryRun') {
      setRun(initial);
      // Let all 9 steps render as Pending before step 1 starts.
      await sleep(DRY_RUN_PENDING_MS);
      for (const p of plan) {
        if (!alive()) return;
        updateStep(p.n, { status: 'running', at: new Date().toISOString() });
        await sleep(DRY_RUN_STEP_MS);
        if (!alive()) return;
        updateStep(p.n, { status: p.outcome, result: p.result, at: new Date().toISOString() });
      }
      const finishedAt = new Date().toISOString();
      const simSteps: ExecStep[] = plan.map((p) => ({
        n: p.n,
        title: p.title,
        description: p.description,
        status: p.outcome,
        result: p.result,
        at: finishedAt,
      }));
      setRun((r) => (r ? { ...r, phase: 'done', finishedAt } : r));
      patchJob(input.jobId, { status: 'Completed', completedAt: finishedAt, resultSummary: 'Dry-run simulation completed — no changes made.' });
      recordOffboardLedger(input, simSteps, 'Completed', finishedAt);
      if (input.source === 'form') setFormCompleted(true);
      setNotice({ tone: 'success', text: `Dry-run simulation for ${name} completed — no changes were made.` });
      return;
    }

    /* ---------- Live Keith-DC01 webhook ---------- */
    const url = resolvedWebhookUrl;
    setRun({ ...initial, live: { url, state: 'sending', message: 'Sending payload to Keith-DC01…' } });
    // A queued job started via "Run Now" must execute immediately on Keith-DC01.
    const sendBody: OffboardWebhookBody =
      input.source === 'queue' ? { ...input.body, executionMode: 'Immediate', scheduledTime: '' } : input.body;
    try {
      const res = await postOffboardWebhook(url, sendBody, directAzureUrl);
      if (!alive()) return;
      const finishedAt = new Date().toISOString();
      if (!res.ok) {
        const message = `Keith-DC01 webhook returned ${describeWebhookFailure(res)}.`;
        const snippet = (res.text || (res.json ? JSON.stringify(res.json) : '')).slice(0, 400);
        setRun((r) =>
          r ? { ...r, phase: 'failed', finishedAt, live: { url, state: 'error', httpStatus: res.status || undefined, message, responseSnippet: snippet } } : r,
        );
        patchJob(input.jobId, { status: 'Failed', completedAt: finishedAt, resultSummary: message });
        setNotice({ tone: 'error', text: `Live offboarding for ${name} failed: ${message}` });
        return;
      }
      const resJson = (res.json && typeof res.json === 'object' ? res.json : {}) as Record<string, unknown>;
      const remoteJobId =
        typeof resJson.jobId === 'string' && resJson.jobId.trim()
          ? resJson.jobId.trim()
          : Array.isArray(resJson.JobIds) && typeof resJson.JobIds[0] === 'string'
            ? resJson.JobIds[0].trim()
            : '';

      const steps = mapWebhookSteps(initial.steps, plan, res.json, finishedAt);
      const anyError = steps.some((s) => s.status === 'error');
      const queued = steps.some((s) => s.status === 'queued');

      // If Keith-DC01 returned HTTP 202 with a jobId, poll GET /api/job-status?jobId=<jobId> every 3s
      // until status is "completed" or "failed", updating the 9 live stage cards in real time.
      if (!res.directDispatch && queued && remoteJobId) {
        const queuedMsg = `Accepted by Keith-DC01 (Job ${remoteJobId.slice(0, 8)}…) — polling live progress every 3s…`;
        const empEmail =
          usersByAlias.get(sendBody.employeeAlias)?.mail || `${sendBody.employeeAlias}@keithteam.com`;
        const seedLiveJob: PersistedLiveOffboardJob = {
          remoteJobId,
          localJobId: input.jobId,
          employeeAlias: sendBody.employeeAlias,
          employeeDisplayName: name,
          employeeEmail: empEmail,
          action: sendBody.action,
          startedAt: new Date().toISOString(),
          state: 'Running',
          currentStage: 'Stage 1/10: Guardrails & Pre-Flight Auth — Dispatched to KEITH-DC01…',
          updatedAt: new Date().toISOString(),
          completedAt: null,
          dqEmailSent: false,
          dqTicketText: '',
          error: null,
          steps: DEFAULT_OFFBOARD_LIVE_STEPS.map((s) => ({ ...s })),
          lines: [],
        };
        let currentLiveJob: PersistedLiveOffboardJob = seedLiveJob;
        finishedNotifiedRef.current = null;
        setLiveOffboardPollError(null);
        setLiveOffboardJob(seedLiveJob);
        savePersistedLiveOffboardJob(seedLiveJob);
        requestAnimationFrame(() => {
          liveOffboardPanelRef.current?.scrollIntoView({ behavior: 'smooth', block: 'start' });
        });

        setRun((r) =>
          r
            ? {
                ...r,
                steps,
                phase: 'running',
                live: {
                  url,
                  state: 'sending',
                  httpStatus: res.status,
                  message: queuedMsg,
                  responseSnippet: res.text.slice(0, 400),
                  remoteJobId,
                  lines: [],
                },
              }
            : r,
        );
        patchJob(input.jobId, { status: 'Running', resultSummary: queuedMsg });

        const maxPolls = 200; // Up to 10 minutes (200 * 3s)
        for (let attempt = 1; attempt <= maxPolls; attempt++) {
          await sleep(LIVE_POLL_INTERVAL_MS);
          if (!alive()) return;
          const jobStatus = await fetchKeithJobStatus(remoteJobId);
          if (!alive()) return;
          if (!jobStatus) {
            setLiveOffboardPollError('Temporary connection hiccup polling /api/job-status.');
            continue;
          }
          setLiveOffboardPollError(null);

          currentLiveJob = applyLiveJobSnapshot(currentLiveJob, jobStatus);
          setLiveOffboardJob(currentLiveJob);

          const mappedSteps = mapJobStatusLinesToSteps(initial.steps, plan, jobStatus);
          const doneCount = mappedSteps.filter(
            (s) => s.status === 'success' || s.status === 'warning' || s.status === 'skipped',
          ).length;

          if (jobStatus.status === 'completed') {
            const doneAt = jobStatus.completedAt || jobStatus.updatedAt || new Date().toISOString();
            const hasStepErr = mappedSteps.some((s) => s.status === 'error');
            const hasWarn = currentLiveJob.state === 'CompletedWithWarnings';
            const doneMsg = hasStepErr
              ? `Keith-DC01 finished with errors (Job ${remoteJobId.slice(0, 8)}…).`
              : hasWarn
                ? `Completed all 10 stages with warnings on Keith-DC01 (Job ${remoteJobId.slice(0, 8)}…).`
                : `Completed all 10 stages on Keith-DC01 (Job ${remoteJobId.slice(0, 8)}…).`;
            setRun((r) =>
              r
                ? {
                    ...r,
                    steps: mappedSteps,
                    phase: hasStepErr ? 'failed' : 'done',
                    finishedAt: doneAt,
                    live: {
                      url,
                      state: hasStepErr ? 'error' : 'accepted',
                      httpStatus: res.status,
                      message: doneMsg,
                      remoteJobId,
                      lines: jobStatus.lines,
                      updatedAt: jobStatus.updatedAt,
                    },
                  }
                : r,
            );
            patchJob(input.jobId, {
              status: hasStepErr ? 'Failed' : 'Completed',
              completedAt: doneAt,
              resultSummary: doneMsg,
            });
            recordOffboardLedger(input, mappedSteps, hasStepErr ? 'Failed' : 'Completed', doneAt);
            triggerPostOffboardCachedRefresh(`${remoteJobId}:${currentLiveJob.state}`);
            if (!hasStepErr && input.source === 'form') setFormCompleted(true);
            setNotice({ tone: hasStepErr ? 'error' : 'success', text: `${name}: ${doneMsg}` });
            return;
          }

          if (jobStatus.status === 'failed') {
            const failAt = jobStatus.completedAt || jobStatus.updatedAt || new Date().toISOString();
            const errDetail = jobStatus.error || 'Keith-DC01 reported a job failure.';
            const failMsg = `Failed on Keith-DC01: ${errDetail}`;
            setRun((r) =>
              r
                ? {
                    ...r,
                    steps: mappedSteps,
                    phase: 'failed',
                    finishedAt: failAt,
                    live: {
                      url,
                      state: 'error',
                      httpStatus: res.status,
                      message: failMsg,
                      responseSnippet: errDetail,
                      remoteJobId,
                      lines: jobStatus.lines,
                      updatedAt: jobStatus.updatedAt,
                    },
                  }
                : r,
            );
            patchJob(input.jobId, { status: 'Failed', completedAt: failAt, resultSummary: failMsg });
            triggerPostOffboardCachedRefresh(`${remoteJobId}:Failed`);
            setNotice({ tone: 'error', text: `${name}: ${failMsg}` });
            return;
          }

          // Still queued or running
          const liveMsg = `${currentLiveJob.currentStage} (${doneCount}/10 complete)`;
          setRun((r) =>
            r
              ? {
                  ...r,
                  steps: mappedSteps,
                  phase: 'running',
                  live: {
                    url,
                    state: 'sending',
                    httpStatus: res.status,
                    message: liveMsg,
                    remoteJobId,
                    lines: jobStatus.lines,
                    updatedAt: jobStatus.updatedAt,
                  },
                }
              : r,
          );
          patchJob(input.jobId, { status: 'Running', resultSummary: liveMsg });
        }
      }

      const message = res.directDispatch
        ? 'Dispatched to Keith-DC01 via Azure Automation (no-cors — the browser cannot read the reply; watch for the receipt email).'
        : anyError
          ? `Keith-DC01 reported a failed step (HTTP ${res.status}).`
          : queued
            ? `Accepted by Keith-DC01 (HTTP ${res.status}) — steps are executing on the server.`
            : `Completed by Keith-DC01 (HTTP ${res.status}).`;
      setRun((r) =>
        r
          ? {
              ...r,
              steps,
              phase: anyError ? 'failed' : 'done',
              finishedAt,
              live: {
                url,
                state: anyError ? 'error' : 'accepted',
                httpStatus: res.directDispatch ? undefined : res.status,
                message,
                responseSnippet: res.text.slice(0, 400),
              },
            }
          : r,
      );
      patchJob(input.jobId, { status: anyError ? 'Failed' : 'Completed', completedAt: finishedAt, resultSummary: message });
      recordOffboardLedger(input, steps, anyError ? 'Failed' : 'Completed', finishedAt);
      if (!anyError && input.source === 'form') setFormCompleted(true);
      setNotice({ tone: anyError ? 'error' : 'success', text: `${name}: ${message}` });
    } catch (err) {
      if (!alive()) return;
      const finishedAt = new Date().toISOString();
      const message =
        err instanceof DOMException && err.name === 'AbortError'
          ? `No response from Keith-DC01 within ${WEBHOOK_TIMEOUT_MS / 1000}s.`
          : `Could not reach the Keith-DC01 webhook (${err instanceof Error ? err.message : String(err)}).`;
      setRun((r) => (r ? { ...r, phase: 'failed', finishedAt, live: { url, state: 'error', message } } : r));
      patchJob(input.jobId, { status: 'Failed', completedAt: finishedAt, resultSummary: message });
      setNotice({ tone: 'error', text: `Live offboarding for ${name} failed: ${message}` });
    }
  };

  const actionLabel = (b: OffboardWebhookBody) => (b.action === 'ConvertToShared' ? 'Convert to Shared Mailbox' : 'Delete Mailbox');
  const displayWebhookUrl = redactWebhookUrl(resolvedWebhookUrl);

  /**
   * Live scheduling: POSTs the payload (executionMode 'Scheduled' + scheduledTime) so
   * C:\PS\Invoke-KeithOffboard.ps1 on Keith-DC01 registers a Windows Scheduled Task.
   */
  const sendLiveSchedule = async (jobId: string, body: OffboardWebhookBody) => {
    const name = body.employeeDisplayName;
    const when = formatScheduled(body.scheduledTime);
    patchJob(jobId, { status: 'Sending to Keith-DC01', resultSummary: undefined });
    try {
      const res = await postOffboardWebhook(resolvedWebhookUrl, body, directAzureUrl);
      const sentAt = new Date().toISOString();
      if (!res.ok) {
        const message = describeWebhookFailure(res);
        patchJob(jobId, { status: 'Schedule Failed', resultSummary: message });
        setNotice({ tone: 'error', text: `Could not schedule ${name} on Keith-DC01: ${message}` });
        return;
      }
      const j = (res.json && typeof res.json === 'object' ? res.json : {}) as { JobIds?: unknown };
      const azureJob = Array.isArray(j.JobIds) && typeof j.JobIds[0] === 'string' ? ` · job ${j.JobIds[0]}` : '';
      patchJob(jobId, {
        status: 'Scheduled on Keith-DC01',
        resultSummary: `Sent ${formatScheduled(sentAt)} (${httpOutcome(res)}${azureJob})`,
        cancelError: undefined,
      });
      setNotice({ tone: 'success', text: `Sent to Keith-DC01 — a Windows Scheduled Task will offboard ${name} at ${when}.` });
    } catch (err) {
      const message =
        err instanceof DOMException && err.name === 'AbortError'
          ? `No response from Keith-DC01 within ${WEBHOOK_TIMEOUT_MS / 1000}s.`
          : `Webhook unreachable (${err instanceof Error ? err.message : String(err)}).`;
      patchJob(jobId, { status: 'Schedule Failed', resultSummary: message });
      setNotice({ tone: 'error', text: `Could not schedule ${name} on Keith-DC01: ${message}` });
    }
  };

  /**
   * Cancels a Keith-DC01 Windows Scheduled Task (action 'CancelScheduled'). On failure the
   * job stays "Scheduled on Keith-DC01" with the error shown on the row so it can be retried.
   */
  const sendCancelScheduled = async (job: KeithOffboardJob) => {
    const name = job.body.employeeDisplayName;
    const request: OffboardCancelRequest = {
      employeeAlias: job.body.employeeAlias,
      employeeDisplayName: job.body.employeeDisplayName,
      action: 'CancelScheduled',
      scheduledTime: job.body.scheduledTime,
      submittedBy,
    };
    patchJob(job.id, { status: 'Cancelling on Keith-DC01', cancelError: undefined });
    const fail = (message: string) => {
      patchJob(job.id, { status: 'Scheduled on Keith-DC01', cancelError: message });
      setNotice({ tone: 'error', text: `Could not cancel ${name} on Keith-DC01: ${message}` });
    };
    try {
      const res = await postOffboardWebhook(resolvedWebhookUrl, request, directAzureUrl);
      if (!res.ok) return fail(describeWebhookFailure(res));
      const at = new Date().toISOString();
      patchJob(job.id, {
        status: 'Cancelled on Keith-DC01',
        completedAt: at,
        cancelError: undefined,
        resultSummary: `Cancelled by ${submittedBy} ${formatScheduled(at)} (${httpOutcome(res)})`,
      });
      setNotice({ tone: 'success', text: `Cancelled the scheduled offboarding for ${name} on Keith-DC01.` });
    } catch (err) {
      fail(
        err instanceof DOMException && err.name === 'AbortError'
          ? `No response from Keith-DC01 within ${WEBHOOK_TIMEOUT_MS / 1000}s.`
          : `Webhook unreachable (${err instanceof Error ? err.message : String(err)}).`,
      );
    }
  };

  const cancelJobOnDc01 = (job: KeithOffboardJob) => {
    if (isRunning || liveConfirm) return;
    requestLiveConfirm({
      employeeName: job.body.employeeDisplayName,
      title: `Cancel scheduled offboarding for ${job.body.employeeDisplayName} on Keith-DC01?`,
      detail: `Keith-DC01 will unregister the Windows Scheduled Task set for ${formatScheduled(job.body.scheduledTime)}. Requested by ${submittedBy}. POST ${displayWebhookUrl}`,
      confirmLabel: 'Confirm Cancel on Keith-DC01',
      dismissLabel: 'Keep Scheduled',
      onConfirm: () => void sendCancelScheduled(job),
    });
  };

  const handleSubmit = () => {
    if (!canSubmit || formLocked || liveConfirm) return;
    const employeeIsDirSynced = employee?.isDirSynced ?? true;
    const body = webhookBody;
    const name = body.employeeDisplayName;
    const mode = runMode;

    if (executionMode === 'Scheduled') {
      const when = formatScheduled(body.scheduledTime);
      const duplicate = jobs.some(
        (j) =>
          (j.status === 'Scheduled (Local Dry-Run)' ||
            j.status === 'Sending to Keith-DC01' ||
            j.status === 'Scheduled on Keith-DC01' ||
            j.status === 'Cancelling on Keith-DC01') &&
          j.body.employeeAlias === body.employeeAlias &&
          j.body.scheduledTime === body.scheduledTime,
      );
      if (duplicate) {
        setNotice({ tone: 'info', text: `${name} is already scheduled for ${when}.` });
        return;
      }
      const scrollToQueue = () =>
        setTimeout(() => {
          if (queueRef.current) scrollIntoNearestScroller(queueRef.current);
        }, 50);

      if (mode === 'DryRun') {
        const job: KeithOffboardJob = {
          id: newId(),
          createdAt: new Date().toISOString(),
          status: 'Scheduled (Local Dry-Run)',
          runMode: mode,
          employeeIsDirSynced,
          body,
        };
        setJobs((js) => [job, ...js]);
        setNotice({ tone: 'success', text: `Scheduled ${name} for ${when} (local Dry-Run). Added to Scheduled & Recent Jobs.` });
        scrollToQueue();
        return;
      }

      requestLiveConfirm({
        employeeName: name,
        detail: `Keith-DC01 will register a Windows Scheduled Task to run "${actionLabel(body)}" at ${when}. POST ${displayWebhookUrl}`,
        onConfirm: () => {
          const job: KeithOffboardJob = {
            id: newId(),
            createdAt: new Date().toISOString(),
            status: 'Sending to Keith-DC01',
            runMode: mode,
            employeeIsDirSynced,
            body,
          };
          setJobs((js) => [job, ...js]);
          scrollToQueue();
          void sendLiveSchedule(job.id, body);
        },
      });
      return;
    }

    const startImmediate = () => {
      const job: KeithOffboardJob = {
        id: newId(),
        createdAt: new Date().toISOString(),
        status: 'Running',
        runMode: mode,
        employeeIsDirSynced,
        body,
      };
      setJobs((js) => [job, ...js]);
      void executeRun({ jobId: job.id, source: 'form', runMode: mode, body, employeeIsDirSynced });
    };

    if (mode === 'DryRun') {
      startImmediate();
      return;
    }
    requestLiveConfirm({
      employeeName: name,
      detail: `Runs immediately: ${actionLabel(body)}. POST ${displayWebhookUrl}`,
      onConfirm: startImmediate,
    });
  };

  const runJobNow = (job: KeithOffboardJob) => {
    if (isRunning || liveConfirm) return;
    const start = () =>
      void executeRun({
        jobId: job.id,
        source: 'queue',
        runMode: job.runMode,
        body: job.body,
        employeeIsDirSynced: job.employeeIsDirSynced,
      });
    if (job.runMode === 'DryRun') {
      start();
      return;
    }
    requestLiveConfirm({
      employeeName: job.body.employeeDisplayName,
      detail: `Runs immediately instead of at the scheduled time: ${actionLabel(job.body)}. POST ${displayWebhookUrl}`,
      onConfirm: start,
    });
  };

  const retryJobSchedule = (job: KeithOffboardJob) => {
    if (isRunning || liveConfirm) return;
    requestLiveConfirm({
      employeeName: job.body.employeeDisplayName,
      detail: `Re-send the schedule: Keith-DC01 will register a Windows Scheduled Task for ${formatScheduled(job.body.scheduledTime)}. POST ${displayWebhookUrl}`,
      onConfirm: () => void sendLiveSchedule(job.id, job.body),
    });
  };

  const cancelJob = (job: KeithOffboardJob) => {
    setJobs((js) => js.filter((j) => j.id !== job.id));
    setNotice({
      tone: 'info',
      text:
        job.status === 'Scheduled on Keith-DC01'
          ? `Removed ${job.body.employeeDisplayName} from the list. The Windows Scheduled Task on Keith-DC01 is still registered.`
          : `Cancelled the scheduled offboarding for ${job.body.employeeDisplayName}.`,
    });
  };

  const retryRun = () => {
    if (!run || isRunning || liveConfirm) return;
    const target = run;
    const start = () =>
      void executeRun({
        jobId: target.jobId,
        source: target.source,
        runMode: target.runMode,
        body: target.body,
        employeeIsDirSynced: target.employeeIsDirSynced,
      });
    if (target.runMode === 'DryRun') {
      start();
      return;
    }
    requestLiveConfirm({
      employeeName: target.body.employeeDisplayName,
      detail: `Retry: ${actionLabel(target.body)}. POST ${displayWebhookUrl}`,
      onConfirm: start,
    });
  };

  const timeEntryNote = useMemo(
    () => (run && run.phase !== 'running' ? buildTimeEntryNote(run, usersByAlias) : ''),
    [run, usersByAlias],
  );
  const runProgress = run ? run.steps.filter((s) => s.status !== 'pending' && s.status !== 'running').length : 0;

  const userLabel = (u?: EntraUser) => (u ? `${u.displayName} (${u.alias})` : undefined);

  return (
    <div
      className={inline ? 'relative w-full' : 'fixed inset-0 z-50 flex items-center justify-center p-4 sm:p-6'}
      role={inline ? undefined : 'presentation'}
      data-testid={inline ? 'offboard-inline-root' : undefined}
    >
      {/* Backdrop (modal mode only) */}
      {!inline && <div className="absolute inset-0 bg-[#1f1b24]/60 backdrop-blur-sm" onClick={requestClose} aria-hidden="true" />}

      {/* Dialog (modal) / embedded panel (inline) */}
      <div
        role={inline ? 'region' : 'dialog'}
        aria-modal={inline ? undefined : true}
        aria-labelledby={titleId}
        className={
          portalEmbedded
            ? `relative flex w-full flex-col rounded-2xl border bg-white shadow-sm transition-colors ${
                isLive ? 'border-[#FC8473] ring-2 ring-[#FC8473]/25' : 'border-gray-200'
              }`
            : inline
              ? 'relative flex w-full flex-col overflow-hidden rounded-xl bg-white shadow-sm ring-1 ring-black/10 lg:h-[calc(100vh-2rem)] lg:min-h-[720px]'
              : 'relative flex max-h-[94vh] w-full max-w-7xl flex-col overflow-hidden rounded-xl bg-white shadow-2xl ring-1 ring-black/10 lg:h-[94vh]'
        }
      >
        {/* ---------------------------------------------------------------- */}
        {/* Header bar — Sleek single-bar workspace card header when embedded */}
        {/* ---------------------------------------------------------------- */}
        {portalEmbedded ? (
          <header className="rounded-t-2xl border-b border-gray-200 bg-white">
            <div className="flex flex-wrap items-center justify-between gap-3 px-6 py-4">
              <div className="flex items-center gap-3">
                <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-xl bg-[#FC8473] text-white shadow-xs">
                  <UserMinus className="h-5 w-5" aria-hidden="true" />
                </div>
                <div>
                  <div className="flex flex-wrap items-center gap-2">
                    <h2 id={titleId} className="text-base font-bold leading-tight text-[#4C4256]">
                      Employee Offboarding
                    </h2>
                    <span
                      className={`inline-flex items-center gap-1 rounded-full px-2.5 py-0.5 text-[10.5px] font-bold uppercase tracking-wide ${
                        isLive
                          ? 'bg-[#FC8473]/15 text-[#b93829] ring-1 ring-[#FC8473]/50'
                          : 'bg-[#536E83]/12 text-[#536E83] ring-1 ring-[#536E83]/30'
                      }`}
                    >
                      {isLive ? (
                        <>
                          <Radio className="h-3 w-3" /> Live Production
                        </>
                      ) : (
                        <>
                          <FlaskConical className="h-3 w-3" /> Dry-Run Simulation
                        </>
                      )}
                    </span>
                  </div>
                  <p className="mt-0.5 text-xs text-gray-500">
                    Exchange Online · Entra ID · Active Directory · Dynamic Quest MSP · Executor:{' '}
                    <span className="font-semibold text-[#4C4256]">{executorDisplayName}</span>
                  </p>
                </div>
              </div>

              <button
                type="button"
                onClick={() => setGuardrailsExpanded((v) => !v)}
                aria-expanded={guardrailsExpanded}
                data-testid="m45-offboard-info-badge"
                className="inline-flex items-center gap-2 rounded-full border border-[#FC8473]/40 bg-[#FC8473]/10 px-3 py-1.5 text-xs font-semibold text-[#4C4256] transition hover:bg-[#FC8473]/15"
              >
                <ShieldCheck className="h-3.5 w-3.5 shrink-0 text-[#FC8473]" aria-hidden="true" />
                <span>Automated Guardrails</span>
                <span className="hidden text-[11px] font-normal text-gray-500 xl:inline">
                  · Teams Voice · KnowBe4 · INKY · Kaseya Backup · Crew/Service Protection
                </span>
                <ChevronDown
                  className={`h-3.5 w-3.5 text-[#4C4256] transition-transform ${guardrailsExpanded ? 'rotate-180' : ''}`}
                />
              </button>
            </div>

            {guardrailsExpanded && (
              <div className="border-t border-[#FC8473]/25 bg-[#FC8473]/[0.07] px-6 py-2.5 text-xs text-[#4C4256]">
                <p className="font-semibold text-[#b93829]">
                  Teams Voice · KnowBe4 · INKY · Kaseya Backup · Crew/Service Account Protection
                </p>
                <p className="mt-0.5 text-gray-600">
                  Automatically unassigns Teams Phone numbers &amp; voice policies, logs itemized group removals,
                  protects permanent service/crew accounts, and emails the checklist for{' '}
                  <strong>KnowBe4, INKY &amp; Kaseya Cloud Backup</strong> to Dynamic Quest.
                </p>
              </div>
            )}
          </header>
        ) : (
          <>
            <header className="shrink-0 bg-[#4C4256] text-white">
              <div className="flex flex-col gap-3 px-6 pt-4 pb-3 lg:flex-row lg:items-center lg:justify-between">
                <div className="flex items-center gap-3">
                  <div className="flex h-10 w-10 shrink-0 items-center justify-center rounded-lg bg-[#FC8473] text-white shadow-inner">
                    <UserMinus className="h-5 w-5" aria-hidden="true" />
                  </div>
                  <div>
                    <div className="flex flex-wrap items-center gap-2">
                      <h2 id={titleId} className="text-lg font-semibold leading-tight tracking-tight">
                        Employee Offboarding
                      </h2>
                      <span className="rounded-full bg-[#FC8473] px-2.5 py-0.5 text-[10.5px] font-bold uppercase tracking-wide text-white">
                        Isolated Offboarding Workspace
                      </span>
                    </div>
                    <p className="text-xs text-[#A0DDCF]">
                      Exchange Online · Entra ID · Active Directory · Dynamic Quest MSP Handoff
                    </p>
                  </div>
                </div>

                {canClose && (
                  <button
                    type="button"
                    onClick={requestClose}
                    className="rounded-md p-1.5 text-white/70 transition hover:bg-white/10 hover:text-white focus:outline-none focus-visible:ring-2 focus-visible:ring-white/60"
                    aria-label="Close offboarding dialog"
                  >
                    <X className="h-5 w-5" />
                  </button>
                )}
              </div>

              {/* Control strip: authenticated executor badge + run mode */}
              <div className="flex flex-col gap-3 border-t border-white/10 bg-black/15 px-6 py-2.5 sm:flex-row sm:items-center sm:justify-between">
                <div className="flex items-center gap-2 text-xs text-white/90">
                  <ShieldCheck className="h-4 w-4 text-[#A0DDCF]" aria-hidden="true" />
                  <span className="text-white/70">Executing IT Admin:</span>
                  <span className="font-semibold text-white">{executorDisplayName}</span>
                  <span className="rounded bg-white/10 px-1.5 py-0.5 font-mono text-[11px] text-[#A0DDCF]">{submittedBy}</span>
                </div>

                {/* Mode switch */}
                <div role="radiogroup" aria-label="Execution target" className="inline-flex rounded-lg bg-black/25 p-0.5 text-xs font-medium">
                  <button
                    type="button"
                    role="radio"
                    aria-checked={!isLive}
                    onClick={() => setRunMode('DryRun')}
                    disabled={isRunning}
                    className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-md px-3 py-1.5 transition ${
                      !isLive ? 'bg-[#536E83] text-white shadow' : 'text-white/75 hover:text-white'
                    }`}
                  >
                    <FlaskConical className="h-3.5 w-3.5" aria-hidden="true" />
                    Dry-Run Simulation
                  </button>
                  <button
                    type="button"
                    role="radio"
                    aria-checked={isLive}
                    onClick={() => setRunMode('LiveWebhook')}
                    disabled={isRunning}
                    className={`inline-flex items-center gap-1.5 whitespace-nowrap rounded-md px-3 py-1.5 transition ${
                      isLive ? 'bg-[#FC8473] text-white shadow' : 'text-white/75 hover:text-white'
                    }`}
                  >
                    <Radio className="h-3.5 w-3.5" aria-hidden="true" />
                    Live Production Execution
                  </button>
                </div>
              </div>

              {/* Coral accent rule for Offboarding */}
              <div className="h-1 bg-[#FC8473]" />
            </header>

            {/* Mode banner */}
            <div
              className={`flex shrink-0 items-center gap-2 px-6 py-1.5 text-xs font-medium ${
                isLive
                  ? 'border-b border-[#FC8473]/40 bg-[#FC8473]/15 text-[#7f1d1d]'
                  : 'border-b border-[#536E83]/25 bg-[#536E83]/10 text-[#536E83]'
              }`}
            >
              {isLive ? (
                <>
                  <ServerCog className="h-4 w-4 text-[#FC8473]" aria-hidden="true" />
                  Live production mode — offboarding changes will apply immediately across Active Directory, Microsoft 365, and Teams.
                </>
              ) : (
                <>
                  <FlaskConical className="h-4 w-4 text-[#536E83]" aria-hidden="true" />
                  Dry-Run Simulation mode — steps are simulated safely without modifying live accounts.
                </>
              )}
            </div>
          </>
        )}

        {/* ---------------------------------------------------------------- */}
        {/* Body — Quick-Fill bar + 2-column layout                          */}
        {/* ---------------------------------------------------------------- */}
        <div
          className={
            portalEmbedded
              ? 'flex flex-col bg-[#F8FAFC]'
              : 'flex min-h-0 flex-1 flex-col overflow-y-auto bg-[#F8FAFC] lg:overflow-hidden'
          }
        >
          <div className="shrink-0 space-y-2.5 px-6 pt-4">
            {liveOffboardJob && (
              <div ref={liveOffboardPanelRef} className="scroll-mt-4">
                <LiveOffboardingStatusPanel
                  job={liveOffboardJob}
                  pollError={liveOffboardPollError}
                  onCheckNow={() => void checkLiveOffboardNow()}
                  onDismiss={() => {
                    savePersistedLiveOffboardJob(null);
                    setLiveOffboardJob(null);
                    setLiveOffboardPollError(null);
                    setRun(null);
                    setFormCompleted(false);
                    setNotice(null);
                  }}
                />
              </div>
            )}

            {!portalEmbedded && (
              <div
                className="flex flex-wrap items-center gap-2 rounded-lg border-l-4 border-[#FC8473] bg-[#FC8473]/10 px-3.5 py-2 text-xs text-[#4C4256]"
                data-testid="m45-offboard-info-badge"
              >
                <span className="inline-flex items-center gap-1 rounded-full bg-[#FC8473] px-2 py-0.5 text-[10.5px] font-bold uppercase tracking-wide text-white">
                  Automated Guardrails
                </span>
                <span>
                  Automatically unassigns Teams Phone numbers &amp; voice policies, logs itemized group removals, protects permanent service/crew accounts, and emails the checklist for <strong>KnowBe4, INKY &amp; Kaseya Cloud Backup</strong> to Dynamic Quest.
                </span>
              </div>
            )}

            <fieldset disabled={formLocked} className="min-w-0">
              <QuickFillPanel
                usersList={directory}
                usersByAlias={usersByAlias}
                geminiApiKey={resolvedGeminiKey}
                onApply={applyQuickFill}
              />
            </fieldset>
          </div>

          <div
            className={
              portalEmbedded
                ? 'grid grid-cols-1 items-start lg:grid-cols-5'
                : 'grid grid-cols-1 lg:min-h-0 lg:flex-1 lg:grid-cols-5 lg:grid-rows-[minmax(0,1fr)]'
            }
          >
            {/* ======================= Left: 5-Question Form ======================= */}
            <div
              className={
                portalEmbedded
                  ? 'space-y-4 px-6 py-4 lg:col-span-3'
                  : 'space-y-4 px-6 py-4 lg:col-span-3 lg:overflow-y-auto'
              }
              data-testid="form-column"
            >
              {formLocked && (
                <div
                  className="flex items-center gap-2 rounded-lg border border-[#4C4256]/20 bg-[#4C4256]/5 px-4 py-2.5 text-xs text-[#4C4256]"
                  data-testid="form-locked-banner"
                >
                  {isRunning ? (
                    <LoaderCircle className="h-4 w-4 shrink-0 animate-spin" aria-hidden="true" />
                  ) : (
                    <CircleCheck className="h-4 w-4 shrink-0 text-[#327864]" aria-hidden="true" />
                  )}
                  {isRunning
                    ? 'Execution in progress — the form is locked.'
                    : 'This offboarding has been executed. Click "Start New Offboarding" to begin another.'}
                </div>
              )}
              <fieldset disabled={formLocked} className="min-w-0 space-y-4">
              {/* ---------------- Q1 ---------------- */}
              <QuestionCard
                title="1. Employee to Offboard"
                icon={<UserMinus className="h-4 w-4" />}
                headerAction={
                  <>
                    <span
                      className="inline-flex items-center gap-1 rounded-full bg-[#327864]/10 px-2.5 py-0.5 text-[11px] font-semibold text-[#327864] ring-1 ring-[#327864]/30"
                      data-testid="live-directory-badge"
                    >
                      Live AD Directory ({directory.length} users)
                    </span>
                    <button
                      type="button"
                      onClick={() => void syncAdDirectory()}
                      disabled={directorySyncing || formLocked}
                      data-testid="sync-ad-button"
                      title="Force a live re-sync from AD/Entra (GET /api/users?refresh=1)"
                      className="inline-flex items-center gap-1 rounded-md border border-gray-300 bg-white px-2 py-0.5 text-[11px] font-semibold text-[#4C4256] transition hover:bg-gray-50 disabled:cursor-wait disabled:opacity-60"
                    >
                      <RotateCcw className={`h-3 w-3 ${directorySyncing ? 'animate-spin' : ''}`} aria-hidden="true" />
                      Sync AD
                    </button>
                  </>
                }
              >
                <FieldLabel htmlFor={employeeInputId}>Employee</FieldLabel>
                <UserSearchInput
                  inputId={employeeInputId}
                  users={directory}
                  onPick={selectEmployee}
                  ariaLabel="Employee to offboard"
                  placeholder="Search by name, alias, email, title, or department…"
                  selectedLabel={userLabel(employee)}
                  onClear={() => selectEmployee('')}
                />
                {employee && (
                  <div className="mt-3 flex flex-wrap gap-1.5" data-testid="employee-summary">
                    <SummaryPill label="Alias" value={employee.alias} />
                    <SummaryPill label="Email" value={employee.mail} />
                    <SummaryPill label="Title" value={`${employee.jobTitle} (${employee.department})`} />
                    <SummaryPill
                      label="Sync Status"
                      value={employee.isDirSynced ? 'AD & Email (Hybrid Synced)' : 'Email Only (Cloud)'}
                      tone={employee.isDirSynced ? 'green' : 'sky'}
                    />
                  </div>
                )}
              </QuestionCard>

              {/* ---------------- Q2 ---------------- */}
              <QuestionCard title="2. When Should This Run?" icon={<CalendarClock className="h-4 w-4" />}>
                <SegmentedControl
                  ariaLabel="Execution timing"
                  value={executionMode}
                  onChange={setExecutionMode}
                  options={[
                    { value: 'Immediate', label: 'Run Immediately', icon: <Zap className="h-4 w-4" /> },
                    {
                      value: 'Scheduled',
                      label: 'Schedule Date & Time (Optional)',
                      icon: <CalendarClock className="h-4 w-4" />,
                    },
                  ]}
                />
                {executionMode === 'Scheduled' && (
                  <div className="mt-3">
                    <FieldLabel htmlFor={scheduleInputId}>Scheduled Execution Time (EST)</FieldLabel>
                    <input
                      id={scheduleInputId}
                      type="datetime-local"
                      value={scheduledTime}
                      min={toLocalInputValue(new Date(now))}
                      onChange={(e) => setScheduledTime(e.target.value)}
                      aria-invalid={schedulePast || undefined}
                      className={`w-full rounded-md border bg-white px-3 py-2 text-sm text-[#1f1b24] focus:outline-none focus:ring-2 sm:w-72 ${
                        schedulePast
                          ? 'border-amber-400 focus:border-amber-500 focus:ring-amber-300/50'
                          : 'border-gray-300 focus:border-[#327864] focus:ring-[#327864]/30'
                      }`}
                    />
                    {scheduleMissing && <FieldWarning testId="warn-schedule">Required when scheduling — pick a future date &amp; time.</FieldWarning>}
                    {schedulePast && <FieldWarning testId="warn-schedule">That time is in the past — choose a future date &amp; time.</FieldWarning>}
                  </div>
                )}
              </QuestionCard>

              {/* ---------------- Q3 ---------------- */}
              <QuestionCard title="3. Mailbox Action & M365 Backup Policy" icon={<Archive className="h-4 w-4" />}>
                <div role="radiogroup" aria-label="Mailbox action" className="grid grid-cols-1 gap-2 sm:grid-cols-2">
                  {(
                    [
                      {
                        value: 'ConvertToShared',
                        label: 'Convert to Shared Mailbox (Recommended)',
                        hint: 'Keeps mail accessible to delegates; frees the user license.',
                        icon: <Archive className="h-4 w-4" />,
                      },
                      {
                        value: 'DeleteMailbox',
                        label: 'Delete Mailbox',
                        hint: 'Mailbox is removed. Delegation, forwarding and auto-reply do not apply.',
                        icon: <Trash2 className="h-4 w-4" />,
                      },
                    ] as const
                  ).map((opt) => {
                    const active = action === opt.value;
                    const danger = opt.value === 'DeleteMailbox';
                    return (
                      <label
                        key={opt.value}
                        className={`flex cursor-pointer items-start gap-2.5 rounded-lg border p-3 transition ${
                          active
                            ? danger
                              ? 'border-amber-400 bg-amber-50 ring-1 ring-amber-300'
                              : 'border-[#327864] bg-[#327864]/5 ring-1 ring-[#327864]/40'
                            : 'border-gray-200 bg-white hover:border-gray-300'
                        }`}
                      >
                        <input
                          type="radio"
                          name="keith-offboard-action"
                          value={opt.value}
                          checked={active}
                          onChange={() => selectAction(opt.value)}
                          className={`mt-0.5 h-4 w-4 ${danger ? 'accent-amber-600' : 'accent-[#327864]'}`}
                        />
                        <span>
                          <span className="flex items-center gap-1.5 text-sm font-semibold text-[#1f1b24]">
                            <span className={danger ? 'text-amber-700' : 'text-[#327864]'}>{opt.icon}</span>
                            {opt.label}
                          </span>
                          <span className="mt-0.5 block text-xs text-gray-500">{opt.hint}</span>
                        </span>
                      </label>
                    );
                  })}
                </div>

                {/* Mandatory M365 Backup Policy callout */}
                {isShared ? (
                  <div
                    role="status"
                    data-testid="m365-backup-callout"
                    data-backup-action="Retain"
                    className="mt-3 flex items-start gap-2 rounded-md border border-[#327864] bg-[#327864]/10 px-3 py-2.5 text-xs text-[#24584a]"
                  >
                    <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                    <p>
                      <strong>M365 Backup Policy: RETAINED</strong> — For users converted to shared mailboxes, there is no
                      need to remove them from M365 backup.
                    </p>
                  </div>
                ) : (
                  <div
                    role="status"
                    data-testid="m365-backup-callout"
                    data-backup-action="Remove"
                    className="mt-3 flex items-start gap-2 rounded-md border border-amber-400 bg-amber-50 px-3 py-2.5 text-xs text-amber-900"
                  >
                    <TriangleAlert className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                    <p>
                      <strong>M365 Backup Policy: REMOVE</strong> — Deleted mailboxes will be flagged for removal from M365
                      backup seat licensing.
                    </p>
                  </div>
                )}
              </QuestionCard>

              {isShared ? (
                <>
                  {/* ---------------- Q4 ---------------- */}
                  <QuestionCard
                    title="4. Mailbox Access & Forwarding"
                    icon={<Users className="h-4 w-4" />}
                    description="Enable either option, both, or neither."
                  >
                    <div className="space-y-4">
                      <div>
                        <CheckboxRow
                          checked={grantDelegates}
                          onChange={(v) => {
                            setGrantDelegates(v);
                            if (!v) setDelegateAliases([]);
                          }}
                          label="Grant Delegate Access (Full Access & Send As)"
                          icon={<Users className="h-4 w-4" />}
                        />
                        {grantDelegates && (
                          <div className="mt-2 pl-6">
                            <UserMultiPicker
                              users={otherUsers}
                              selected={delegateAliases}
                              onChange={setDelegateAliases}
                              ariaLabel="Delegates"
                              usersByAlias={usersByAlias}
                            />
                            {delegatesMissing && (
                              <FieldWarning testId="warn-delegates">Add at least one delegate, or uncheck this option.</FieldWarning>
                            )}
                          </div>
                        )}
                      </div>

                      <div>
                        <CheckboxRow
                          checked={forwardEnabled}
                          onChange={(v) => {
                            setForwardEnabled(v);
                            if (!v) setForwardToAlias('');
                          }}
                          label="Forward Incoming Emails To"
                          icon={<Forward className="h-4 w-4" />}
                        />
                        {forwardEnabled && (
                          <div className="mt-2 pl-6">
                            <UserSearchInput
                              inputId={forwardInputId}
                              users={otherUsers}
                              onPick={setForwardToAlias}
                              ariaLabel="Forwarding recipient"
                              placeholder="Search forwarding recipient…"
                              selectedLabel={userLabel(forwardToAlias ? usersByAlias.get(forwardToAlias) : undefined)}
                              onClear={() => setForwardToAlias('')}
                            />
                            {forwardMissing && (
                              <FieldWarning testId="warn-forward">Choose a forwarding recipient, or uncheck this option.</FieldWarning>
                            )}
                          </div>
                        )}
                      </div>
                    </div>
                  </QuestionCard>

                  {/* ---------------- Q5 ---------------- */}
                  <QuestionCard title="5. Out-of-Office Auto-Reply" icon={<MessageSquareText className="h-4 w-4" />}>
                    <ToggleSwitch
                      checked={setAutoReply}
                      onChange={setSetAutoReply}
                      label="Enable Out-of-Office Auto-Reply?"
                    />
                    {setAutoReply && (
                      <div className="mt-4 space-y-4 border-t border-gray-100 pt-4">
                        <div>
                          <FieldLabel htmlFor={contactInputId}>
                            Contact Person Listed in Auto-Reply
                            {useCustomAutoReply && <span className="ml-1 font-normal normal-case text-gray-400">(optional with Custom Message)</span>}
                          </FieldLabel>
                          <UserSearchInput
                            inputId={contactInputId}
                            users={otherUsers}
                            onPick={(alias) => {
                              setManualContactAlias(alias);
                              setContactOverridden(true);
                            }}
                            ariaLabel="Auto-reply contact"
                            placeholder="Search contact person…"
                            selectedLabel={userLabel(replyContact)}
                            onClear={() => {
                              // Clearing a manual override reverts to the smart default.
                              setManualContactAlias('');
                              setContactOverridden(false);
                            }}
                          />
                          {contactMissing ? (
                            <FieldWarning testId="warn-contact">
                              Required for the Standard KEITH template — select a contact (or add a delegate / forwarding recipient in Q4).
                            </FieldWarning>
                          ) : (
                            <p className="mt-1 flex items-center gap-1 text-xs text-gray-500" data-testid="contact-hint">
                              {contactOverridden ? (
                                <>
                                  Manually selected.
                                  {suggestedContactAlias && suggestedContactAlias !== manualContactAlias && (
                                    <button
                                      type="button"
                                      onClick={() => {
                                        setManualContactAlias('');
                                        setContactOverridden(false);
                                      }}
                                      className="inline-flex items-center gap-0.5 font-medium text-[#327864] hover:underline"
                                    >
                                      <RotateCcw className="h-3 w-3" /> Use suggested ({suggestedContactAlias})
                                    </button>
                                  )}
                                </>
                              ) : suggestedContactAlias ? (
                                <>
                                  <Check className="h-3 w-3 text-[#327864]" /> Auto-filled from {suggestedContactSource} in Q4.
                                </>
                              ) : (
                                <>
                                  <Info className="h-3 w-3" /> Defaults to the forwarding recipient or first delegate from Q4.
                                </>
                              )}
                            </p>
                          )}
                        </div>

                        <div>
                          <FieldLabel>Auto-Reply Template</FieldLabel>
                          <SegmentedControl
                            ariaLabel="Auto-reply template"
                            value={useCustomAutoReply ? 'custom' : 'standard'}
                            onChange={(v) => setUseCustomAutoReply(v === 'custom')}
                            options={[
                              { value: 'standard', label: 'Standard KEITH Transition Template' },
                              { value: 'custom', label: 'Custom Message' },
                            ]}
                          />
                          {useCustomAutoReply && (
                            <div className="mt-3">
                              <FieldLabel htmlFor={customMsgId}>Custom Auto-Reply Message</FieldLabel>
                              <textarea
                                id={customMsgId}
                                rows={5}
                                value={customAutoReply}
                                onChange={(e) => setCustomAutoReply(e.target.value)}
                                placeholder="Thank you for your email. I am no longer with KEITH…"
                                aria-invalid={customMissing || undefined}
                                className={`w-full resize-y rounded-md border bg-white px-3 py-2 text-sm text-[#1f1b24] placeholder:text-gray-400 focus:outline-none focus:ring-2 ${
                                  customMissing
                                    ? 'border-amber-400 focus:border-amber-500 focus:ring-amber-300/50'
                                    : 'border-gray-300 focus:border-[#327864] focus:ring-[#327864]/30'
                                }`}
                              />
                              <div className="mt-0.5 flex items-start justify-between gap-2">
                                {customMissing ? (
                                  <FieldWarning testId="warn-custom">Required — enter the custom auto-reply message.</FieldWarning>
                                ) : (
                                  <span />
                                )}
                                <p className="mt-1 shrink-0 text-[11px] text-gray-400">{customAutoReply.length} characters</p>
                              </div>
                            </div>
                          )}
                        </div>
                      </div>
                    )}
                  </QuestionCard>
                </>
              ) : (
                <div
                  data-testid="q4-q5-disabled-note"
                  className="flex items-start gap-2 rounded-lg border border-dashed border-gray-300 bg-white px-4 py-3 text-xs text-gray-500"
                >
                  <Info className="mt-0.5 h-4 w-4 shrink-0" aria-hidden="true" />
                  Questions 4 (Mailbox Access &amp; Forwarding) and 5 (Out-of-Office Auto-Reply) do not apply when the
                  mailbox is being deleted.
                </div>
              )}
              </fieldset>

              {/* ---------------- Scheduled & Recent Jobs ---------------- */}
              <div ref={queueRef} className="scroll-mt-4">
                <JobsQueueCard
                  jobs={jobs}
                  busy={isRunning || !!liveConfirm}
                  now={now}
                  onRunNow={runJobNow}
                  onCancel={cancelJob}
                  onRetrySchedule={retryJobSchedule}
                  onCancelOnDc01={cancelJobOnDc01}
                  onClearHistory={() => setJobs((js) => js.filter(isPendingJob))}
                />
              </div>
            </div>

            {/* ================ Right: Tracker + Preview + Payload Inspector ================ */}
            <aside
              ref={previewColRef}
              className={
                portalEmbedded
                  ? 'space-y-4 px-6 pb-6 lg:sticky lg:top-[76px] lg:col-span-2 lg:self-start lg:py-4 lg:pl-0'
                  : 'space-y-4 px-6 pb-4 lg:col-span-2 lg:overflow-y-auto lg:py-4 lg:pl-0'
              }
              data-testid="preview-column"
            >
              {run && (
                <ExecutionTrackerCard
                  run={run}
                  note={timeEntryNote}
                  onRetry={run.runMode === 'LiveWebhook' && run.phase === 'failed' ? retryRun : undefined}
                  onDismiss={run.source === 'queue' || run.phase === 'failed' ? () => setRun(null) : undefined}
                />
              )}
              <AutoReplyPreviewCard
                isShared={isShared}
                autoReplyOn={payload.setAutoReply}
                mailbox={employee?.mail ?? ''}
                useCustom={payload.useCustomAutoReply}
                html={webhookBody.autoReplyHtmlPreview}
                missing={autoReplyMissing}
                issues={autoReplyIssues}
              />
              <OffboardSummaryEmailCard
                body={webhookBody}
                executedByName={executorDisplayName}
                employeeDepartment={employee?.department ?? ''}
                employeeOffice={employee?.isDirSynced ? 'Hybrid AD & Entra' : 'Cloud Only'}
                steps={run?.steps}
                ready={canSubmit}
                portalEmbedded={portalEmbedded}
              />
            </aside>
          </div>
        </div>

        {/* Live safety confirmation */}
        {liveConfirm && <LiveConfirmBar request={liveConfirm} onConfirm={confirmLive} onCancel={() => setLiveConfirm(null)} />}

        {/* Footer */}
        <footer
          className={`flex shrink-0 flex-col gap-3 border-t border-gray-200 bg-gray-50 px-6 py-3 sm:flex-row sm:items-center sm:justify-between ${
            portalEmbedded ? 'rounded-b-2xl' : ''
          }`}
        >
          <div className="min-h-[1.25rem] min-w-0 text-xs" aria-live="polite" data-testid="submit-blockers">
            {isRunning ? (
              <span className="inline-flex items-center gap-1 font-medium text-[#4C4256]">
                <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                {liveOffboardJob?.state === 'Running' ? (
                  (() => {
                    const activeStage =
                      liveOffboardJob.steps.find((s) => s.status === 'running') ??
                      [...liveOffboardJob.steps].reverse().find((s) => s.status !== 'pending') ??
                      liveOffboardJob.steps[0];
                    return `Step ${activeStage?.n ?? 1} of ${liveOffboardJob.steps.length} · ${liveOffboardJob.currentStage}`;
                  })()
                ) : run?.runMode === 'LiveWebhook' ? (
                  `Step ${Math.min(runProgress + 1, 9)} of 9 · ${run.live?.message || 'Executing offboarding actions…'}`
                ) : (
                  `Executing dry-run simulation… step ${Math.min(runProgress + 1, 9)} of 9`
                )}
              </span>
            ) : notice ? (
              <span
                data-testid="footer-notice"
                data-tone={notice.tone}
                className={`inline-flex items-center gap-1 font-medium ${
                  notice.tone === 'error' ? 'text-red-700' : notice.tone === 'success' ? 'text-[#327864]' : 'text-[#4C4256]'
                }`}
              >
                {notice.tone === 'error' ? (
                  <CircleX className="h-3.5 w-3.5 shrink-0" />
                ) : notice.tone === 'success' ? (
                  <CircleCheck className="h-3.5 w-3.5 shrink-0" />
                ) : (
                  <Info className="h-3.5 w-3.5 shrink-0" />
                )}
                {notice.text}
                <button type="button" onClick={() => setNotice(null)} aria-label="Dismiss notice" className="ml-1 rounded p-0.5 opacity-60 hover:opacity-100">
                  <X className="h-3 w-3" />
                </button>
              </span>
            ) : formCompleted ? (
              <span className="inline-flex items-center gap-1 font-medium text-[#327864]">
                <CircleCheck className="h-3.5 w-3.5" /> Execution finished — copy the time-entry note from the Execution Tracker.
              </span>
            ) : canSubmit ? (
              <span className="inline-flex items-center gap-1 font-medium text-[#327864]">
                <Check className="h-3.5 w-3.5" /> Ready to {executionMode === 'Scheduled' ? 'schedule' : 'execute'}.
              </span>
            ) : (
              <span className="inline-flex items-center gap-1 font-medium text-amber-700" title={blockers.join('\n')}>
                <TriangleAlert className="h-3.5 w-3.5 shrink-0" /> {blockers[0]}
                {blockers.length > 1 && <span className="font-normal text-gray-500">(+{blockers.length - 1} more)</span>}
              </span>
            )}
          </div>
          <div className="flex shrink-0 items-center justify-end gap-2">
            {canClose && (
              <button
                type="button"
                onClick={requestClose}
                disabled={isRunning}
                className="rounded-md border border-gray-300 bg-white px-4 py-2 text-sm font-medium text-[#4C4256] transition hover:bg-gray-100 focus:outline-none focus-visible:ring-2 focus-visible:ring-[#4C4256]/40 disabled:cursor-not-allowed disabled:opacity-50"
              >
                {formCompleted ? 'Close' : 'Cancel'}
              </button>
            )}
            {formCompleted ? (
              <button
                type="button"
                onClick={() => onReset(submittedBy, runMode)}
                data-testid="start-new-offboarding"
                className="inline-flex items-center gap-1.5 rounded-md bg-[#4C4256] px-4 py-2 text-sm font-semibold text-white shadow-sm transition hover:bg-[#3d3546]"
              >
                <RotateCcw className="h-4 w-4" aria-hidden="true" /> Start New Offboarding
              </button>
            ) : (
              <button
                type="button"
                onClick={handleSubmit}
                disabled={!canSubmit || isRunning || !!liveConfirm}
                data-testid="submit-offboarding"
                className="inline-flex items-center gap-1.5 rounded-md bg-[#FC8473] px-4 py-2 text-sm font-semibold text-white shadow-sm transition hover:bg-[#e87262] focus:outline-none focus-visible:ring-2 focus-visible:ring-[#FC8473]/50 focus-visible:ring-offset-2 disabled:cursor-not-allowed disabled:opacity-50"
              >
                {isRunning ? (
                  <>
                    <LoaderCircle className="h-4 w-4 animate-spin" aria-hidden="true" /> Executing…
                  </>
                ) : executionMode === 'Scheduled' ? (
                  <>
                    <CalendarClock className="h-4 w-4" aria-hidden="true" /> Schedule Offboarding
                  </>
                ) : (
                  <>
                    <Zap className="h-4 w-4" aria-hidden="true" /> Execute Offboarding Now
                  </>
                )}
              </button>
            )}
          </div>
        </footer>
      </div>
    </div>
  );
}
