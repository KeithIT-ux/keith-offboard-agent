/**
 * RescheduleStartDateModal.tsx
 * ---------------------------------------------------------------------------
 * 1-Click Start Date Rescheduler Modal for both HR and IT users.
 * Calls POST /api/submissions/:id/reschedule to:
 *  - Update startDate + previousStartDate + startDateHistory in submissions.json
 *  - Automatically PATCH the Outlook 1st Day calendar event if calendarEventId exists
 *  - Dispatch async [START DATE CHANGED] Teams card + Email alert (Dry-Run safe)
 * ---------------------------------------------------------------------------
 */

import { useEffect, useState } from 'react';
import {
  AlertTriangle,
  Bell,
  CalendarClock,
  CheckCircle2,
  FlaskConical,
  LoaderCircle,
  Mail,
  X,
} from 'lucide-react';
import type {
  CalendarRescheduleStatus,
  PortalSubmissionRecord,
  PortalUser,
} from '../types/portal';

function extractHm(iso?: string | null, fallback = '08:00'): string {
  if (!iso) return fallback;
  const match = /T(\d{2}:\d{2})/.exec(iso);
  return match ? match[1] : fallback;
}

export interface RescheduleStartDateModalProps {
  submission: PortalSubmissionRecord | null;
  currentUser: PortalUser;
  onClose: () => void;
  onRescheduled: (updated: PortalSubmissionRecord) => void;
}

export default function RescheduleStartDateModal({
  submission,
  currentUser,
  onClose,
  onRescheduled,
}: RescheduleStartDateModalProps) {
  const [newStartDate, setNewStartDate] = useState('');
  const [newStartTime, setNewStartTime] = useState('08:00');
  const [newEndTime, setNewEndTime] = useState('08:30');
  const [reason, setReason] = useState('');
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [resultBanner, setResultBanner] = useState<{
    text: string;
    tone: 'success' | 'warn';
  } | null>(null);

  useEffect(() => {
    if (!submission) return;
    setNewStartDate(submission.startDate || submission.hrData?.startDate || '');
    setNewStartTime(extractHm(submission.calendarStart, '08:00'));
    setNewEndTime(extractHm(submission.calendarEnd, '08:30'));
    setReason('');
    setSubmitting(false);
    setError(null);
    setResultBanner(null);
  }, [submission]);

  if (!submission) return null;

  const currentStartDate = submission.startDate || submission.hrData?.startDate || 'TBD';
  const assignedEmail = submission.assignedEmail || submission.proposedEmail || 'Pending Assignment';
  const hasCalendarEvent = Boolean(submission.calendarEventId);
  const isDryRun = Boolean(submission.isDryRun);

  const canSubmit = Boolean(newStartDate && /^\d{4}-\d{2}-\d{2}$/.test(newStartDate)) && !submitting;

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!canSubmit) return;
    setSubmitting(true);
    setError(null);
    setResultBanner(null);

    try {
      const res = await fetch(
        `/api/submissions/${encodeURIComponent(submission.handoffId)}/reschedule`,
        {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            Accept: 'application/json',
            'x-keith-user-email': currentUser.email,
            'x-keith-user-role': currentUser.role,
          },
          body: JSON.stringify({
            newStartDate,
            newStartTime,
            newEndTime,
            reason: reason.trim(),
            notifyTeams: true,
            notifyEmail: true,
            changedByName: currentUser.displayName,
            changedByEmail: currentUser.email,
          }),
        },
      );
      const text = await res.text();
      if (!res.ok) {
        let msg = text || `HTTP ${res.status}`;
        try {
          const parsedErr = JSON.parse(text) as { error?: string };
          if (parsedErr.error) msg = parsedErr.error;
        } catch {
          /* raw message */
        }
        throw new Error(msg);
      }
      const parsed = JSON.parse(text) as {
        ok?: boolean;
        submission?: PortalSubmissionRecord;
        record?: PortalSubmissionRecord;
        calendarRescheduleStatus?: CalendarRescheduleStatus;
        calendarRescheduleError?: string | null;
      };
      const updated = parsed.submission ?? parsed.record;
      if (!updated) throw new Error('Server did not return an updated onboarding record.');

      const calStatus = parsed.calendarRescheduleStatus ?? 'NoCalendarEvent';
      if (calStatus === 'Updated') {
        setResultBanner({
          tone: 'success',
          text: `Date updated (${currentStartDate} → ${newStartDate}) · Outlook 1st Day invite moved automatically.`,
        });
      } else if (calStatus === 'EventNotFound' || calStatus === 'Failed') {
        setResultBanner({
          tone: 'warn',
          text: `Date updated (${currentStartDate} → ${newStartDate}) · Outlook move skipped (${calStatus}: ${parsed.calendarRescheduleError || 'see audit log'}).`,
        });
      } else {
        setResultBanner({
          tone: 'success',
          text: `Date updated (${currentStartDate} → ${newStartDate}) · Teams & email reschedule alerts queued.`,
        });
      }

      onRescheduled(updated);
      window.setTimeout(() => {
        onClose();
      }, 1100);
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Unable to reschedule start date.');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div
      className="fixed inset-0 z-50 flex items-center justify-center p-4"
      role="dialog"
      aria-modal="true"
      data-testid="reschedule-start-date-modal"
    >
      <div
        className="absolute inset-0 bg-[#1f1b24]/55 backdrop-blur-xs"
        onClick={() => {
          if (!submitting) onClose();
        }}
      />

      <div className="relative w-full max-w-lg overflow-hidden rounded-2xl border border-gray-200 bg-white shadow-2xl">
        {/* Header */}
        <div className="flex items-center justify-between gap-3 bg-[#4C4256] px-5 py-4 text-white">
          <div className="flex items-center gap-2.5">
            <span className="flex h-9 w-9 items-center justify-center rounded-xl bg-white/12 text-[#A0DDCF]">
              <CalendarClock className="h-5 w-5" />
            </span>
            <div>
              <h3 className="text-sm font-bold leading-snug">Change Start Date</h3>
              <p className="text-[11px] text-[#A0DDCF]">
                {submission.employeeName} · {assignedEmail}
              </p>
            </div>
          </div>
          <button
            type="button"
            disabled={submitting}
            onClick={onClose}
            aria-label="Close reschedule modal"
            className="rounded-lg p-1.5 text-white/80 hover:bg-white/10 hover:text-white disabled:opacity-40"
          >
            <X className="h-4 w-4" />
          </button>
        </div>

        <form onSubmit={(e) => void handleSubmit(e)} className="space-y-4 p-5 text-xs">
          {/* Current Status & Live Outlook Invite Pill */}
          <div className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-gray-200 bg-[#F8FAFC] px-3.5 py-2.5">
            <div>
              <span className="block text-[10px] font-bold uppercase tracking-wide text-gray-400">
                Current Start Date
              </span>
              <span className="text-sm font-bold text-[#4C4256]">{currentStartDate}</span>
            </div>
            {hasCalendarEvent ? (
              <span
                data-testid="reschedule-outlook-auto-pill"
                className="inline-flex items-center gap-1 rounded-full bg-[#327864]/15 px-2.5 py-1 text-[11px] font-bold text-[#327864]"
              >
                <CheckCircle2 className="h-3.5 w-3.5" />
                Outlook 1st Day invite will move automatically
              </span>
            ) : (
              <span
                data-testid="reschedule-no-outlook-pill"
                className="inline-flex items-center gap-1 rounded-full bg-[#536E83]/15 px-2.5 py-1 text-[11px] font-semibold text-[#536E83]"
              >
                <Bell className="h-3.5 w-3.5" />
                No Outlook invite yet · updates portal &amp; alerts
              </span>
            )}
          </div>

          {/* Dry-Run Safety Notice */}
          {isDryRun && (
            <div
              data-testid="reschedule-dryrun-notice"
              className="flex items-start gap-2 rounded-xl border border-amber-300 bg-amber-50 px-3.5 py-2.5 text-xs text-amber-950"
            >
              <FlaskConical className="mt-0.5 h-4 w-4 shrink-0 text-amber-600" />
              <span>
                <strong className="uppercase tracking-wide text-amber-800">Dry-Run Safety Mode:</strong>{' '}
                Only <strong>{currentUser.email}</strong> will receive the test email and Outlook calendar update (if created). No HR, VPs, or managers will be notified.
              </span>
            </div>
          )}

          {/* New Start Date + Optional Calendar Window */}
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-3">
            <div className={hasCalendarEvent ? 'sm:col-span-1' : 'sm:col-span-3'}>
              <label className="mb-1 block text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                New Start Date <span className="text-[#FC8473]">*</span>
              </label>
              <input
                type="date"
                required
                value={newStartDate}
                onChange={(e) => setNewStartDate(e.target.value)}
                data-testid="reschedule-new-date-input"
                className="w-full rounded-lg border border-gray-300 px-3 py-2 text-xs font-semibold text-[#1f1b24] focus:border-[#327864] focus:outline-none"
              />
            </div>

            {hasCalendarEvent && (
              <>
                <div>
                  <label className="mb-1 block text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                    Start Time (ET)
                  </label>
                  <input
                    type="time"
                    value={newStartTime}
                    onChange={(e) => setNewStartTime(e.target.value)}
                    className="w-full rounded-lg border border-gray-300 px-2.5 py-2 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  />
                </div>
                <div>
                  <label className="mb-1 block text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
                    End Time (ET)
                  </label>
                  <input
                    type="time"
                    value={newEndTime}
                    onChange={(e) => setNewEndTime(e.target.value)}
                    className="w-full rounded-lg border border-gray-300 px-2.5 py-2 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
                  />
                </div>
              </>
            )}
          </div>

          {/* Reason */}
          <div>
            <label className="mb-1 block text-[11px] font-bold uppercase tracking-wide text-[#4C4256]">
              Reason for Change <span className="font-normal text-gray-400">(optional)</span>
            </label>
            <input
              type="text"
              value={reason}
              onChange={(e) => setReason(e.target.value)}
              data-testid="reschedule-reason-input"
              placeholder="e.g. Candidate requested 1-week push"
              className="w-full rounded-lg border border-gray-300 px-3 py-2 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none"
            />
          </div>

          {/* Impact Summary Strip */}
          <div className="rounded-xl border border-[#536E83]/25 bg-[#536E83]/6 px-3.5 py-2.5 text-[11.5px] text-[#4C4256]">
            <p className="font-bold text-[#4C4256]">What happens when you confirm:</p>
            <ul className="mt-1 space-y-1 text-gray-600">
              <li className="flex items-center gap-1.5">
                <CheckCircle2 className="h-3.5 w-3.5 shrink-0 text-[#327864]" />
                Updates start date in KEITH Portal &amp; logs audit history
              </li>
              {hasCalendarEvent && (
                <li className="flex items-center gap-1.5">
                  <CalendarClock className="h-3.5 w-3.5 shrink-0 text-[#327864]" />
                  Moves Outlook <strong>1st Day</strong> event on <code>IT@keithteam.com</code> &amp; notifies invitees
                </li>
              )}
              <li className="flex items-center gap-1.5">
                <Mail className="h-3.5 w-3.5 shrink-0 text-[#536E83]" />
                {isDryRun
                  ? `Posts [DRY-RUN] Teams card & sends test notice ONLY to ${currentUser.email}`
                  : 'Posts [START DATE CHANGED] Teams card & emails IT, HR, and Supervisor'}
              </li>
            </ul>
          </div>

          {/* Feedback / Error Banners */}
          {error && (
            <div className="flex items-start gap-2 rounded-lg border border-[#FC8473] bg-[#FFF7F5] px-3 py-2 text-xs font-semibold text-[#7f1d1d]">
              <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-[#FC8473]" />
              <span>{error}</span>
            </div>
          )}

          {resultBanner && (
            <div
              data-testid="reschedule-result-banner"
              className={`flex items-start gap-2 rounded-lg border px-3 py-2 text-xs font-semibold ${
                resultBanner.tone === 'success'
                  ? 'border-[#327864]/40 bg-[#F2F8F6] text-[#327864]'
                  : 'border-amber-300 bg-amber-50 text-amber-900'
              }`}
            >
              {resultBanner.tone === 'success' ? (
                <CheckCircle2 className="mt-0.5 h-4 w-4 shrink-0 text-[#327864]" />
              ) : (
                <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-amber-600" />
              )}
              <span>{resultBanner.text}</span>
            </div>
          )}

          {/* Footer Buttons */}
          <div className="flex items-center justify-end gap-2 border-t border-gray-100 pt-3">
            <button
              type="button"
              disabled={submitting}
              onClick={onClose}
              className="rounded-lg border border-gray-300 bg-white px-4 py-2 text-xs font-semibold text-[#4C4256] hover:bg-gray-50 disabled:opacity-50"
            >
              Cancel
            </button>
            <button
              type="submit"
              disabled={!canSubmit}
              data-testid="reschedule-confirm-btn"
              className={`inline-flex items-center gap-1.5 rounded-lg px-4 py-2 text-xs font-bold text-white shadow-xs transition disabled:cursor-not-allowed disabled:opacity-50 ${
                isDryRun ? 'bg-amber-600 hover:bg-amber-700' : 'bg-[#327864] hover:bg-[#286352]'
              }`}
            >
              {submitting ? (
                <>
                  <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                  Updating Date…
                </>
              ) : (
                <>
                  <CalendarClock className="h-3.5 w-3.5" />
                  Save New Start Date
                </>
              )}
            </button>
          </div>
        </form>
      </div>
    </div>
  );
}
