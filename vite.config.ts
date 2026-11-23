import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { defineConfig, loadEnv, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';

const execFileAsync = promisify(execFile);

const OFFBOARD_PROXY_PATH = '/api/offboard';
const ONBOARD_PROXY_PATH = '/api/onboard';
const ONBOARD_HR_SUBMIT_PATH = '/api/onboard/hr-submit';
const ONBOARD_HR_EDIT_PATH = '/api/onboard/hr-edit';
const ONBOARD_IT_COMPLETE_PATH = '/api/onboard/it-complete';
const TEST_TEAMS_WEBHOOK_PATH = '/api/test-teams-webhook';
const SUBMISSIONS_PATH = '/api/submissions';
const USERS_PROXY_PATH = '/api/users';
const ONBOARD_OPTIONS_PROXY_PATH = '/api/onboard-options';
const VALIDATE_ALIAS_PROXY_PATH = '/api/validate-alias';
const CHECK_ALIAS_PATH = '/api/check-alias';
const JOB_STATUS_PROXY_PATH = '/api/job-status';
const DEFAULT_DC01_ORIGIN = 'http://KEITH-DC01:8765';
const CANONICAL_PORTAL_ORIGIN = 'https://keith-dc01:8765';
const DEFAULT_TEAMS_WEBHOOK_URL =
  'https://default0be9ed4346404eb0a1c9df1d79ec0b.21.environment.api.powerplatform.com:443/powerautomate/automations/direct/cu/02/workflows/85e786c9fcf94aac9efd33d6a473a983/triggers/manual/paths/invoke?api-version=1';
const MAX_BODY_BYTES = 512 * 1024;
const UPSTREAM_TIMEOUT_MS = 25_000;

const SUBMISSIONS_FILE = path.resolve(process.cwd(), 'data', 'submissions.json');

const HR_EMAILS = new Set([
  'nconnors@keithteam.com',
  'jwerthaiser@keithteam.com',
  'rmagee@keithteam.com',
]);

const IT_EMAILS = new Set([
  'denglish@keithteam.com',
  'amorales@keithteam.com',
  'dbrown@keithteam.com',
  'it@keithteam.com',
]);

/** Hides query strings (tokens/keys) in log output. */
const redact = (url: string) => url.replace(/[?#].*$/, '?…');

function sendJson(res: ServerResponse, status: number, body: unknown) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json; charset=utf-8');
  res.setHeader('Cache-Control', 'no-store');
  res.end(JSON.stringify(body));
}

function readBody(req: IncomingMessage): Promise<string> {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks: Buffer[] = [];
    req.on('data', (chunk: Buffer) => {
      size += chunk.length;
      if (size > MAX_BODY_BYTES) {
        reject(new Error('Request body too large'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => resolve(Buffer.concat(chunks).toString('utf8')));
    req.on('error', reject);
  });
}

function ensureSubmissionsStore(): Record<string, unknown>[] {
  try {
    if (!fs.existsSync(SUBMISSIONS_FILE)) return [];
    const raw = fs.readFileSync(SUBMISSIONS_FILE, 'utf8');
    const parsed = JSON.parse(raw) as unknown;
    return Array.isArray(parsed) ? (parsed as Record<string, unknown>[]) : [];
  } catch {
    return [];
  }
}

function writeSubmissionsStore(records: Record<string, unknown>[]) {
  try {
    fs.mkdirSync(path.dirname(SUBMISSIONS_FILE), { recursive: true });
    fs.writeFileSync(SUBMISSIONS_FILE, JSON.stringify(records, null, 2), 'utf8');
  } catch (err) {
    console.warn('[keith-portal-api] Failed to persist submissions.json:', err);
  }
}

function isExcludedStagingAccount(u: Record<string, unknown>): boolean {
  const email = String(u.email ?? u.mail ?? u.userPrincipalName ?? '').trim().toLowerCase();
  const display = String(u.displayName ?? u.name ?? '').trim();
  const alias = String(u.alias ?? '').trim().toLowerCase();
  if (email.startsWith('kb4admin@') || alias === 'kb4admin') return true;
  if (/knowbe4/i.test(display) || /knowbe4/i.test(email)) return true;
  if (/^(?:crew\s*\d+|service|svc[-_]|conf(?:erence)?\s*room|board\s*room|training\s*room|wellness\s*room|vehicle|truck|fleet|kna\s*admin)/i.test(display)) {
    return true;
  }
  return false;
}

function sanitizeRecordForHr(rec: Record<string, unknown>): Record<string, unknown> {
  const isCompleted = rec.status === 'Completed';
  const hrRaw = (rec.hrData && typeof rec.hrData === 'object' ? rec.hrData : {}) as Record<string, unknown>;
  return {
    handoffId: rec.handoffId,
    workflowType: rec.workflowType,
    isDryRun: false,
    createdAt: rec.createdAt,
    updatedAt: rec.updatedAt,
    completedAt: rec.completedAt,
    submittedByName: rec.submittedByName,
    submittedByEmail: rec.submittedByEmail,
    status: rec.status,
    employeeName: rec.employeeName,
    assignedEmail: isCompleted ? rec.assignedEmail : '',
    title: rec.title,
    department: rec.department,
    location: rec.location,
    startDate: rec.startDate,
    // Keep non-technical HR intake answers intact so HR can edit pending requests
    hrData: hrRaw,
  };
}

function escHtml(s: unknown): string {
  return String(s ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function buildHrTeamsAdaptiveCard(rec: Record<string, unknown>, _portalOrigin: string = CANONICAL_PORTAL_ORIGIN) {
  const handoffId = String(rec.handoffId ?? '');
  const part2Url = `${CANONICAL_PORTAL_ORIGIN}/?tab=it-queue&handoffId=${encodeURIComponent(handoffId)}`;
  const startDate = String(rec.startDate ?? 'TBD');
  const htmlText = [
    `<p><strong>New Hire Onboarding Handoff: ${escHtml(rec.employeeName)}</strong></p>`,
    `<p><strong>Title:</strong> ${escHtml(rec.title)}<br/>`,
    `<strong>Department:</strong> ${escHtml(rec.department)} (${escHtml(rec.location)})<br/>`,
    `<strong>Start Date:</strong> ${escHtml(startDate)}<br/>`,
    `<strong>HR Submitter:</strong> ${escHtml(rec.submittedByName)} (${escHtml(rec.submittedByEmail)})<br/>`,
    `<a href="${part2Url}">Complete IT Setup (Part 2) &rarr;</a></p>`,
  ].join('');
  return {
    type: 'message',
    text: htmlText,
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
              text: `New Hire Onboarding Handoff: ${String(rec.employeeName ?? '')}`,
              weight: 'Bolder',
              size: 'Medium',
              wrap: true,
            },
            {
              type: 'TextBlock',
              text: "<at>Doyle English</at> <at>Alexis Morales</at> <at>D'Angelo Brown</at> — HR submitted a new hire request for Part 2 setup.",
              wrap: true,
            },
            {
              type: 'FactSet',
              facts: [
                { title: 'Role', value: `${String(rec.title ?? '')} (${String(rec.department ?? '')})` },
                { title: 'Location', value: String(rec.location ?? '') },
                { title: 'Start Date', value: startDate },
                { title: 'Submitted By', value: `${String(rec.submittedByName ?? '')} (${String(rec.submittedByEmail ?? '')})` },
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
              { type: 'mention', text: '<at>Doyle English</at>', mentioned: { id: 'denglish@keithteam.com', name: 'Doyle English' } },
              { type: 'mention', text: '<at>Alexis Morales</at>', mentioned: { id: 'amorales@keithteam.com', name: 'Alexis Morales' } },
              { type: 'mention', text: "<at>D'Angelo Brown</at>", mentioned: { id: 'dbrown@keithteam.com', name: "D'Angelo Brown" } },
            ],
          },
        },
      },
    ],
  };
}

function buildItCompletedTeamsCard(rec: Record<string, unknown>, _portalOrigin: string = CANONICAL_PORTAL_ORIGIN) {
  const historyUrl = `${CANONICAL_PORTAL_ORIGIN}/?tab=it-history`;
  const htmlText = [
    `<p><strong>KEITH Onboarding Completed by ${escHtml(rec.executedByName ?? 'IT Admin')}</strong></p>`,
    `<p><strong>New Hire Name:</strong> ${escHtml(rec.employeeName)}<br/>`,
    `<strong>Assigned Email:</strong> ${escHtml(rec.assignedEmail)}<br/>`,
    `<strong>Title &amp; Dept:</strong> ${escHtml(rec.title)} &middot; ${escHtml(rec.department)} (${escHtml(rec.location)})<br/>`,
    `<a href="${historyUrl}">View IT Ledger &rarr;</a></p>`,
  ].join('');
  return {
    type: 'message',
    text: htmlText,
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
              text: `Completed by ${String(rec.executedByName ?? 'IT Admin')}`,
              weight: 'Bolder',
              size: 'Medium',
              color: 'Good',
            },
            {
              type: 'FactSet',
              facts: [
                { title: 'New Hire', value: String(rec.employeeName ?? '') },
                { title: 'Assigned Email', value: String(rec.assignedEmail ?? '') },
                { title: 'Dept & Location', value: `${String(rec.department ?? '')} · ${String(rec.location ?? '')}` },
              ],
            },
          ],
          actions: [
            {
              type: 'Action.OpenUrl',
              title: 'View IT History',
              url: historyUrl,
            },
          ],
        },
      },
    ],
  };
}

async function dispatchTeamsWebhookViaPowershell(
  record: Record<string, unknown>,
  eventType: 'hr-handoff' | 'it-completed',
  teamsWebhookUrl: string,
) {
  const backendPs1 = path.resolve(process.cwd(), 'Keith-DC01-Portal-Backend.ps1');
  if (!fs.existsSync(backendPs1)) {
    return { sent: false, statusCode: 0, responseBody: '', error: 'Keith-DC01-Portal-Backend.ps1 not found' };
  }
  const b64Rec = Buffer.from(JSON.stringify(record), 'utf8').toString('base64');
  const script = [
    `$ErrorActionPreference = 'Stop'`,
    `. '${backendPs1.replace(/'/g, "''")}' -TeamsWebhookUrl '${teamsWebhookUrl.replace(/'/g, "''")}'`,
    `$rec = [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('${b64Rec}')) | ConvertFrom-Json`,
    `$res = Send-KeithTeamsWebhook -Record $rec -EventType '${eventType}'`,
    `$res | ConvertTo-Json -Depth 6 -Compress`,
  ].join('; ');
  const { stdout } = await execFileAsync(
    'powershell.exe',
    ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', script],
    { timeout: 25_000, maxBuffer: 1024 * 1024 },
  );
  const lastLine = stdout.trim().split(/\r?\n/).pop() || '{}';
  return JSON.parse(lastLine) as Record<string, unknown>;
}

function keithOffboardProxy(env: Record<string, string>): Plugin {
  const dc01Origin = (env.KEITH_DC01_ORIGIN || DEFAULT_DC01_ORIGIN).trim().replace(/\/+$/, '');
  const offboardTarget = (
    env.AZURE_OFFBOARD_WEBHOOK_URL ||
    env.VITE_OFFBOARD_WEBHOOK_URL ||
    `${dc01Origin}${OFFBOARD_PROXY_PATH}`
  ).trim();
  const onboardTarget = (env.KEITH_ONBOARD_API_URL || `${dc01Origin}${ONBOARD_PROXY_PATH}`).trim();
  const teamsWebhookUrl = (env.TEAMS_ONBOARDING_WEBHOOK_URL || DEFAULT_TEAMS_WEBHOOK_URL).trim();

  const GET_ROUTES: Record<string, string> = {
    [USERS_PROXY_PATH]: (env.KEITH_USERS_API_URL || `${dc01Origin}${USERS_PROXY_PATH}`).trim(),
    [ONBOARD_OPTIONS_PROXY_PATH]: `${dc01Origin}${ONBOARD_OPTIONS_PROXY_PATH}`,
    [VALIDATE_ALIAS_PROXY_PATH]: `${dc01Origin}${VALIDATE_ALIAS_PROXY_PATH}`,
    [CHECK_ALIAS_PATH]: `${dc01Origin}${VALIDATE_ALIAS_PROXY_PATH}`,
    [JOB_STATUS_PROXY_PATH]: `${dc01Origin}${JOB_STATUS_PROXY_PATH}`,
  };

  const handler = async (req: IncomingMessage, res: ServerResponse, next: (err?: unknown) => void) => {
    const rawUrl = req.url ?? '';
    const [pathname, query = ''] = rawUrl.split('?');

    /* ---------------- 1. GET /api/submissions (Role-Filtered Ledger) ---------------- */
    if (pathname === SUBMISSIONS_PATH) {
      if (req.method === 'GET') {
        const callerEmail = String(req.headers['x-keith-user-email'] ?? '').trim().toLowerCase();
        const headerRole = String(req.headers['x-keith-user-role'] ?? '').trim().toUpperCase();
        const effectiveRole: 'HR' | 'IT' =
          IT_EMAILS.has(callerEmail) || (headerRole === 'IT' && !HR_EMAILS.has(callerEmail)) ? 'IT' : 'HR';

        const allRecords = ensureSubmissionsStore();
        const filtered =
          effectiveRole === 'HR'
            ? allRecords
                .filter((r) => r.workflowType === 'Onboarding' && r.isDryRun !== true)
                .map(sanitizeRecordForHr)
            : allRecords;
        return sendJson(res, 200, { submissions: filtered, role: effectiveRole });
      }

      if (req.method === 'POST') {
        try {
          const parsed = JSON.parse(await readBody(req)) as Record<string, unknown>;
          if (!parsed.handoffId) return sendJson(res, 400, { error: 'handoffId required' });
          const all = ensureSubmissionsStore();
          const idx = all.findIndex((r) => r.handoffId === parsed.handoffId);
          if (idx >= 0) all[idx] = { ...all[idx], ...parsed };
          else all.unshift(parsed);
          writeSubmissionsStore(all);
          return sendJson(res, 200, { ok: true, record: parsed });
        } catch (err) {
          return sendJson(res, 400, { error: err instanceof Error ? err.message : 'Invalid JSON' });
        }
      }
      res.setHeader('Allow', 'GET, POST');
      return sendJson(res, 405, { error: 'Method not allowed' });
    }

    /* ---------------- 2. POST /api/onboard/hr-submit ---------------- */
    if (pathname === ONBOARD_HR_SUBMIT_PATH && req.method === 'POST') {
      try {
        const body = JSON.parse(await readBody(req)) as Record<string, unknown>;
        const nowIso = new Date().toISOString();
        const handoffId = String(body.handoffId || `KEITH-${Date.now().toString(36).toUpperCase()}`);
        const record: Record<string, unknown> = {
          handoffId,
          workflowType: 'Onboarding',
          isDryRun: false,
          createdAt: nowIso,
          updatedAt: nowIso,
          submittedByName: body.submittedByName,
          submittedByEmail: body.submittedByEmail,
          status: 'SentForIT',
          employeeName: body.employeeName,
          assignedEmail: '',
          title: body.title,
          department: body.department,
          location: body.location,
          startDate: body.startDate,
          hrData: body.hrData,
        };

        const all = ensureSubmissionsStore();
        all.unshift(record);
        writeSubmissionsStore(all);

        const portalOrigin = CANONICAL_PORTAL_ORIGIN;
        if (teamsWebhookUrl) {
          dispatchTeamsWebhookViaPowershell(record, 'hr-handoff', teamsWebhookUrl).catch((e) => {
            console.warn('[teams-webhook] OAuth2 PowerShell dispatch failed, card payload kept for DC01:', e);
            void buildHrTeamsAdaptiveCard(record, portalOrigin);
          });
        }

        // Notify Keith-DC01 hr-submit listener if available (best effort)
        fetch(`${dc01Origin}${ONBOARD_HR_SUBMIT_PATH}`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(record),
          signal: AbortSignal.timeout(4_000),
        }).catch(() => {});

        return sendJson(res, 201, { ok: true, record });
      } catch (err) {
        return sendJson(res, 400, { error: err instanceof Error ? err.message : 'Invalid HR payload' });
      }
    }

    /* ---------------- 3. PATCH /api/onboard/hr-edit ---------------- */
    if (pathname === ONBOARD_HR_EDIT_PATH && (req.method === 'PATCH' || req.method === 'POST')) {
      try {
        const body = JSON.parse(await readBody(req)) as Record<string, unknown>;
        const handoffId = String(body.handoffId ?? '');
        const all = ensureSubmissionsStore();
        const idx = all.findIndex((r) => r.handoffId === handoffId);
        if (idx === -1) return sendJson(res, 404, { error: 'Handoff record not found.' });
        if (all[idx].status === 'Completed') {
          return sendJson(res, 409, { error: 'Cannot edit a request after IT provisioning is Completed.' });
        }
        const updated: Record<string, unknown> = {
          ...all[idx],
          updatedAt: new Date().toISOString(),
          employeeName: body.employeeName ?? all[idx].employeeName,
          title: body.title ?? all[idx].title,
          department: body.department ?? all[idx].department,
          location: body.location ?? all[idx].location,
          startDate: body.startDate ?? all[idx].startDate,
          hrData: body.hrData ?? all[idx].hrData,
        };
        all[idx] = updated;
        writeSubmissionsStore(all);
        return sendJson(res, 200, { ok: true, record: updated });
      } catch (err) {
        return sendJson(res, 400, { error: err instanceof Error ? err.message : 'Invalid HR edit payload' });
      }
    }

    /* ---------------- 4. POST /api/onboard/it-complete ---------------- */
    if (pathname === ONBOARD_IT_COMPLETE_PATH && req.method === 'POST') {
      try {
        const body = JSON.parse(await readBody(req)) as Record<string, unknown>;
        const isDryRun = Boolean(body.isDryRun);
        const nowIso = new Date().toISOString();
        const sourceHandoffId = typeof body.handoffId === 'string' && body.handoffId ? body.handoffId : '';
        const hrData = (body.hrData && typeof body.hrData === 'object' ? body.hrData : {}) as Record<string, unknown>;
        const itData = (body.itData && typeof body.itData === 'object' ? body.itData : {}) as Record<string, unknown>;

        if (!isDryRun) {
          const dc01Payload = {
            operation: 'OnboardUser',
            firstName: hrData.firstName,
            middleName: hrData.middleName,
            lastName: hrData.lastName,
            displayName: body.employeeName,
            alias: itData.alias,
            email: itData.email,
            tempPassword: itData.tempPassword,
            licenseBundle: itData.licenseBundle,
            forceDqLicensePurchase: itData.forceDqLicensePurchase,
            licenseOutOfStock: itData.licenseOutOfStock,
            title: hrData.professionalTitle,
            certificationAcronyms: body.certificationsLine ?? '',
            facsimileTelephoneNumber: body.certificationsLine ?? '',
            office: body.location,
            startDate: hrData.startDate,
            department: hrData.department,
            supervisorAlias: hrData.supervisorAlias,
            supervisorName: hrData.supervisorName,
            supervisorEmail: hrData.supervisorEmail,
            excludeFromKnowBe4: hrData.excludeFromKnowBe4,
            targetOu: itData.targetOu,
            teamsPhoneNumber: itData.teamsPhoneNumber,
            cellPhone: itData.cellPhone,
            m365Groups: body.m365GroupsFinal,
            distributionLists: body.distributionListsFinal,
            sharedMailboxes: [],
            addToNoMfaGroup: true,
            noMfaGroupId: '84a89bcb-0a34-43f8-abba-1bedd3429b7a',
            executionMode: itData.executionMode ?? 'Immediate',
            scheduledTime: itData.scheduledTime ?? '',
            submittedBy: body.executedByEmail,
            dqCcInternalItOnly: ['IT@keithteam.com', 'denglish@keithteam.com', 'amorales@keithteam.com', 'dbrown@keithteam.com'],
            neverCcHr: true,
          };

          const upstream = await fetch(onboardTarget, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
            body: JSON.stringify(dc01Payload),
            signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
          });
          if (!upstream.ok) {
            const errTxt = await upstream.text();
            return sendJson(res, upstream.status, {
              error: `Keith-DC01 onboarding returned HTTP ${upstream.status}: ${errTxt.slice(0, 200)}`,
            });
          }
        }

        const recordId = isDryRun
          ? `DRYRUN-${Date.now().toString(36).toUpperCase()}`
          : sourceHandoffId || `ONB-${Date.now().toString(36).toUpperCase()}`;

        const all = ensureSubmissionsStore();
        const existingIdx = !isDryRun && sourceHandoffId ? all.findIndex((r) => r.handoffId === sourceHandoffId) : -1;

        const completedRecord: Record<string, unknown> = {
          ...(existingIdx >= 0 ? all[existingIdx] : {}),
          handoffId: recordId,
          workflowType: 'Onboarding',
          isDryRun,
          createdAt: existingIdx >= 0 ? all[existingIdx].createdAt : nowIso,
          updatedAt: nowIso,
          completedAt: nowIso,
          submittedByName: body.submittedByName,
          submittedByEmail: body.submittedByEmail,
          executedByName: body.executedByName,
          executedByEmail: body.executedByEmail,
          status: 'Completed',
          employeeName: body.employeeName,
          assignedEmail: body.assignedEmail,
          title: body.title,
          department: body.department,
          location: body.location,
          startDate: body.startDate,
          hrData,
          itData,
          dqEmailHtml: body.dqEmailHtml,
          executionLog: [
            `Account Mode: ${isDryRun ? 'Dry-Run Simulation (No live AD/M365 changes)' : 'Live Production Provisioning'}`,
            `Assigned Email: ${String(body.assignedEmail ?? '')}${itData.aliasFallbackUsed ? ' (Rule 2 Collision Fallback)' : ' (Rule 1 Primary)'}`,
            `Target OU: ${String(itData.targetOu ?? '')}`,
            `License Tier: ${String(itData.licenseBundle ?? '')}${itData.licenseOutOfStock || itData.forceDqLicensePurchase ? ' (DQ License Purchase Triggered)' : ''}`,
            `Teams Phone: ${String(itData.teamsPhoneNumber || 'Not Assigned')}`,
            `No MFA Staging: Added to 84a89bcb-0a34-43f8-abba-1bedd3429b7a`,
            `Dynamic Quest Report: Sent to helpdesk@dynamicquest.com (CC: IT Only — HR excluded)`,
          ],
        };

        if (existingIdx >= 0) {
          all[existingIdx] = completedRecord;
        } else {
          all.unshift(completedRecord);
        }
        writeSubmissionsStore(all);

        const portalOrigin = CANONICAL_PORTAL_ORIGIN;
        if (!isDryRun && teamsWebhookUrl) {
          dispatchTeamsWebhookViaPowershell(completedRecord, 'it-completed', teamsWebhookUrl).catch((e) => {
            console.warn('[teams-webhook] IT completion alert failed:', e);
            void buildItCompletedTeamsCard(completedRecord, portalOrigin);
          });
        }

        return sendJson(res, 200, { ok: true, record: completedRecord });
      } catch (err) {
        return sendJson(res, 502, {
          error: err instanceof Error ? err.message : 'Unable to complete IT onboarding.',
        });
      }
    }

    /* ---------------- 4b. POST /api/test-teams-webhook ---------------- */
    if (pathname === TEST_TEAMS_WEBHOOK_PATH && req.method === 'POST') {
      const callerEmail = String(req.headers['x-keith-user-email'] ?? '').trim().toLowerCase();
      if (!IT_EMAILS.has(callerEmail)) {
        return sendJson(res, 403, { error: 'Only IT Administrators may call POST /api/test-teams-webhook.' });
      }
      try {
        let body: Record<string, unknown> = {};
        try {
          const rawBody = await readBody(req);
          if (rawBody.trim()) body = JSON.parse(rawBody) as Record<string, unknown>;
        } catch {
          /* allow empty body */
        }
        const eventType = body.eventType === 'it-completed' ? 'it-completed' : 'hr-handoff';
        const sampleRecord: Record<string, unknown> = {
          handoffId: String(body.handoffId || `KEITH-TEST-${Date.now().toString(36).toUpperCase()}`),
          employeeName: String(body.employeeName || 'Test Hire (Webhook Verification)'),
          assignedEmail: 'thire@keithteam.com',
          title: 'Civil Project Engineer',
          department: 'Civil',
          location: 'Corporate Office',
          startDate: new Date(Date.now() + 7 * 86400_000).toISOString().slice(0, 10),
          submittedByName: 'KEITH IT Verification',
          submittedByEmail: callerEmail,
          executedByName: callerEmail,
        };
        const result = await dispatchTeamsWebhookViaPowershell(sampleRecord, eventType, teamsWebhookUrl);
        return sendJson(res, 200, { ok: Boolean(result.sent), ...result });
      } catch (err) {
        return sendJson(res, 500, {
          ok: false,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }

    /* ---------------- 5. Existing GET Proxy Routes (+ KB4Admin Filter) ---------------- */
    if (pathname in GET_ROUTES) {
      if (req.method !== 'GET') {
        res.setHeader('Allow', 'GET');
        return sendJson(res, 405, { error: `Method not allowed — GET ${pathname}.` });
      }
      const base = GET_ROUTES[pathname];
      const upstreamUrl = query ? `${base}${base.includes('?') ? '&' : '?'}${query}` : base;
      const started = Date.now();
      try {
        const upstream = await fetch(upstreamUrl, {
          method: 'GET',
          headers: { Accept: 'application/json' },
          signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
        });
        let text = await upstream.text();

        // Enforce KB4Admin + Crew/Room/Service account exclusion on /api/onboard-options server-side
        if (pathname === ONBOARD_OPTIONS_PROXY_PATH && upstream.ok) {
          try {
            const parsed = JSON.parse(text) as Record<string, unknown>;
            if (Array.isArray(parsed.noMfaStagingUsers)) {
              parsed.noMfaStagingUsers = (parsed.noMfaStagingUsers as Record<string, unknown>[]).filter(
                (u) => !isExcludedStagingAccount(u),
              );
              text = JSON.stringify(parsed);
            }
          } catch {
            /* forward raw text if non-JSON */
          }
        }

        console.log(`[keith-offboard-proxy] GET ${rawUrl} → ${upstreamUrl} ${upstream.status} (${Date.now() - started}ms)`);
        res.statusCode = upstream.status;
        res.setHeader('Content-Type', upstream.headers.get('content-type') ?? 'application/json; charset=utf-8');
        res.setHeader('Cache-Control', 'no-store');
        res.end(text);
      } catch (err) {
        const reason = err instanceof Error ? (err.name === 'TimeoutError' ? `timed out after ${UPSTREAM_TIMEOUT_MS / 1000}s` : err.message) : String(err);
        console.warn(`[keith-offboard-proxy] GET ${rawUrl} → ${upstreamUrl} FAILED: ${reason}`);
        sendJson(res, 502, { error: `Could not reach backend endpoint (${pathname}): ${reason}` });
      }
      return;
    }

    /* ---------------- 6. Existing POST Proxy Routes (/api/offboard & /api/onboard) ---------------- */
    if (pathname !== OFFBOARD_PROXY_PATH && pathname !== ONBOARD_PROXY_PATH) return next();

    const target = pathname === ONBOARD_PROXY_PATH ? onboardTarget : offboardTarget;
    if (req.method !== 'POST') {
      res.setHeader('Allow', 'POST');
      return sendJson(res, 405, { error: `Method not allowed — POST JSON to ${pathname}.` });
    }
    if (!/^https?:\/\//i.test(target)) {
      return sendJson(res, 503, { error: `Upstream URL for ${pathname} is not configured.` });
    }

    let raw: string;
    try {
      raw = await readBody(req);
      JSON.parse(raw);
    } catch (err) {
      return sendJson(res, 400, { error: `Invalid JSON body (${err instanceof Error ? err.message : String(err)}).` });
    }

    const started = Date.now();
    try {
      const upstream = await fetch(target, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json', Accept: 'application/json' },
        body: raw,
        signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
      });
      const text = await upstream.text();
      console.log(`[keith-offboard-proxy] POST ${pathname} → ${redact(target)} ${upstream.status} (${Date.now() - started}ms)`);
      res.statusCode = upstream.status;
      res.setHeader('Content-Type', upstream.headers.get('content-type') ?? 'application/json; charset=utf-8');
      res.setHeader('Cache-Control', 'no-store');
      res.end(text);
    } catch (err) {
      const reason = err instanceof Error ? (err.name === 'TimeoutError' ? `timed out after ${UPSTREAM_TIMEOUT_MS / 1000}s` : err.message) : String(err);
      console.warn(`[keith-offboard-proxy] POST ${pathname} → ${redact(target)} FAILED: ${reason}`);
      sendJson(res, 502, { error: `Could not reach ${pathname} upstream: ${reason}` });
    }
  };

  return {
    name: 'keith-offboard-proxy',
    configureServer(server) {
      server.middlewares.use(handler);
    },
    configurePreviewServer(server) {
      server.middlewares.use(handler);
    },
  };
}

// https://vite.dev/config/
export default defineConfig(({ mode }) => {
  // '' prefix → also load non-VITE_ vars (AZURE_OFFBOARD_WEBHOOK_URL, TEAMS_ONBOARDING_WEBHOOK_URL stay server-side).
  const env = loadEnv(mode, process.cwd(), '');
  return {
    plugins: [react(), tailwindcss(), keithOffboardProxy(env)],
    cacheDir: path.join(os.tmpdir(), 'keith-offboard-vite-cache'),
    optimizeDeps: {
      include: ['@google/genai', '@azure/msal-browser'],
    },
    server: {
      port: 5173,
      strictPort: false,
    },
  };
});
