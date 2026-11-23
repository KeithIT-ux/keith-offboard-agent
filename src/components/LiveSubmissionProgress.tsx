/**
 * LiveSubmissionProgress.tsx
 * ---------------------------------------------------------------------------
 * Reusable executive Live Staged Progress Bar + timing hook for:
 *  - Part 1 (HrNewHireWizard): New Hire Request submission
 *  - Part 2 (ItOnboardingWorkspace): IT Provisioning & Dry-Run execution
 * Supports both full "card" (above submit footer) and "compact" (right rail).
 * ---------------------------------------------------------------------------
 */

import { useCallback, useEffect, useRef, useState } from 'react';
import { CheckCircle2, CircleAlert, Clock, FlaskConical, LoaderCircle } from 'lucide-react';

export type SubmissionProgressPhase = 'idle' | 'running' | 'completed' | 'error';

export interface ServerTimingsMs {
  validation?: number;
  persistence?: number;
  notifications?: number;
  provisioning?: number;
  total?: number;
}

export interface StagedProgressState {
  phase: SubmissionProgressPhase;
  activeStage: number;
  percent: number;
  elapsedMs: number;
  timingsMs: ServerTimingsMs | null;
  errorMessage: string | null;
}

export function formatElapsedSeconds(ms: number): string {
  const safe = Math.max(0, ms);
  return `${(safe / 1000).toFixed(1)}s`;
}

/**
 * Manages live staged progress, smooth percentage climb, and a 100ms elapsed timer.
 * Always call strictly above any conditional returns in parent components.
 */
export function useStagedSubmissionProgress(stageCount = 4) {
  const [phase, setPhase] = useState<SubmissionProgressPhase>('idle');
  const [activeStage, setActiveStage] = useState(0);
  const [percent, setPercent] = useState(0);
  const [elapsedMs, setElapsedMs] = useState(0);
  const [timingsMs, setTimingsMs] = useState<ServerTimingsMs | null>(null);
  const [errorMessage, setErrorMessage] = useState<string | null>(null);

  const startedAtRef = useRef<number>(0);
  const timerRef = useRef<number | null>(null);
  const stageTimersRef = useRef<number[]>([]);

  const clearAllTimers = useCallback(() => {
    if (timerRef.current !== null) {
      window.clearInterval(timerRef.current);
      timerRef.current = null;
    }
    for (const id of stageTimersRef.current) {
      window.clearTimeout(id);
    }
    stageTimersRef.current = [];
  }, []);

  useEffect(() => () => clearAllTimers(), [clearAllTimers]);

  const start = useCallback(
    (autoAdvanceDelaysMs: number[] = [320, 950, 2100]) => {
      clearAllTimers();
      const now = performance.now();
      startedAtRef.current = now;
      setPhase('running');
      setActiveStage(0);
      setPercent(14);
      setElapsedMs(0);
      setTimingsMs(null);
      setErrorMessage(null);

      timerRef.current = window.setInterval(() => {
        const dt = performance.now() - startedAtRef.current;
        setElapsedMs(dt);
        // Gentle asymptotic creep toward 94% while waiting on server
        setPercent((prev) => {
          if (prev >= 94) return prev;
          return Math.min(94, Math.round(prev + Math.max(0.8, (94 - prev) * 0.045)));
        });
      }, 100);

      autoAdvanceDelaysMs.forEach((delay, idx) => {
        const targetStage = Math.min(stageCount - 1, idx + 1);
        const targetPct = Math.min(90, Math.round(((targetStage + 0.4) / stageCount) * 100));
        const tid = window.setTimeout(() => {
          setActiveStage((curr) => (curr < targetStage ? targetStage : curr));
          setPercent((curr) => (curr < targetPct ? targetPct : curr));
        }, delay);
        stageTimersRef.current.push(tid);
      });
    },
    [clearAllTimers, stageCount],
  );

  const setStage = useCallback(
    (stageIndex: number) => {
      const clamped = Math.max(0, Math.min(stageCount - 1, stageIndex));
      const floorPct = Math.min(92, Math.round(((clamped + 0.45) / stageCount) * 100));
      setActiveStage((curr) => (curr < clamped ? clamped : curr));
      setPercent((curr) => (curr < floorPct ? floorPct : curr));
    },
    [stageCount],
  );

  const complete = useCallback(
    (serverTimings?: ServerTimingsMs | null) => {
      clearAllTimers();
      const dt = startedAtRef.current > 0 ? performance.now() - startedAtRef.current : 0;
      setElapsedMs(dt);
      setActiveStage(stageCount);
      setPercent(100);
      setPhase('completed');
      setTimingsMs(serverTimings ?? null);
      setErrorMessage(null);
    },
    [clearAllTimers, stageCount],
  );

  const fail = useCallback(
    (message: string) => {
      clearAllTimers();
      const dt = startedAtRef.current > 0 ? performance.now() - startedAtRef.current : 0;
      setElapsedMs(dt);
      setPhase('error');
      setErrorMessage(message);
    },
    [clearAllTimers],
  );

  const reset = useCallback(() => {
    clearAllTimers();
    startedAtRef.current = 0;
    setPhase('idle');
    setActiveStage(0);
    setPercent(0);
    setElapsedMs(0);
    setTimingsMs(null);
    setErrorMessage(null);
  }, [clearAllTimers]);

  return {
    state: { phase, activeStage, percent, elapsedMs, timingsMs, errorMessage } as StagedProgressState,
    start,
    setStage,
    complete,
    fail,
    reset,
  };
}

export interface LiveSubmissionProgressProps {
  state: StagedProgressState;
  stages: string[];
  variant?: 'card' | 'compact';
  isDryRun?: boolean;
  runningTitle?: string;
  completedTitle?: string;
  testId?: string;
}

export default function LiveSubmissionProgress({
  state,
  stages,
  variant = 'card',
  isDryRun = false,
  runningTitle = 'Submitting Request…',
  completedTitle = 'Completed',
  testId,
}: LiveSubmissionProgressProps) {
  if (state.phase === 'idle') return null;

  const isRunning = state.phase === 'running';
  const isDone = state.phase === 'completed';
  const isError = state.phase === 'error';
  const elapsedLabel = formatElapsedSeconds(state.elapsedMs);
  const currentStageText = isDone
    ? `${completedTitle} in ${elapsedLabel}`
    : isError
      ? state.errorMessage || 'Submission failed'
      : stages[Math.min(state.activeStage, stages.length - 1)] || runningTitle;

  const barColor = isError
    ? 'bg-[#FC8473]'
    : isDryRun
      ? 'bg-amber-500'
      : 'bg-[#327864]';

  const borderTone = isError
    ? 'border-[#FC8473] bg-[#FFF7F5]'
    : isDryRun
      ? 'border-amber-300 bg-amber-50/70'
      : isDone
        ? 'border-[#327864]/40 bg-[#F2F8F6]'
        : 'border-[#327864]/30 bg-white';

  /* -------------------- COMPACT VARIANT (RIGHT SUMMARY RAIL) -------------------- */
  if (variant === 'compact') {
    return (
      <div
        data-testid={testId || 'live-progress-compact'}
        className={`rounded-xl border px-3 py-2.5 text-[11px] shadow-2xs transition ${borderTone}`}
      >
        <div className="flex items-center justify-between gap-2">
          <span className="flex min-w-0 items-center gap-1.5 font-bold text-[#4C4256]">
            {isRunning ? (
              <LoaderCircle className={`h-3.5 w-3.5 shrink-0 animate-spin ${isDryRun ? 'text-amber-600' : 'text-[#327864]'}`} />
            ) : isDone ? (
              <CheckCircle2 className={`h-3.5 w-3.5 shrink-0 ${isDryRun ? 'text-amber-600' : 'text-[#327864]'}`} />
            ) : (
              <CircleAlert className="h-3.5 w-3.5 shrink-0 text-[#FC8473]" />
            )}
            <span className="truncate">{isDone ? `Completed in ${elapsedLabel}` : currentStageText}</span>
          </span>
          <span className="flex shrink-0 items-center gap-1.5 font-mono text-[10.5px] font-bold text-[#536E83]">
            <span>{state.percent}%</span>
            {!isDone && <span>· {elapsedLabel}</span>}
          </span>
        </div>

        <div className="mt-1.5 h-1.5 w-full overflow-hidden rounded-full bg-gray-200">
          <div
            className={`h-full rounded-full transition-all duration-300 ease-out ${barColor}`}
            style={{ width: `${state.percent}%` }}
          />
        </div>
      </div>
    );
  }

  /* -------------------- FULL CARD VARIANT (ABOVE ACTION FOOTER) -------------------- */
  const serverBreakdownParts: string[] = [];
  if (isDone && state.timingsMs) {
    if (typeof state.timingsMs.validation === 'number') {
      serverBreakdownParts.push(`validate ${state.timingsMs.validation}ms`);
    }
    if (typeof state.timingsMs.provisioning === 'number') {
      serverBreakdownParts.push(`provision ${state.timingsMs.provisioning}ms`);
    }
    if (typeof state.timingsMs.persistence === 'number') {
      serverBreakdownParts.push(`save ${state.timingsMs.persistence}ms`);
    }
    if (typeof state.timingsMs.notifications === 'number') {
      serverBreakdownParts.push(`notify ${state.timingsMs.notifications}ms`);
    }
  }

  return (
    <div
      data-testid={testId || 'live-progress-card'}
      role="status"
      aria-live="polite"
      className={`rounded-xl border p-4 shadow-xs transition ${borderTone}`}
    >
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="flex items-center gap-2">
          {isRunning ? (
            <span
              className={`flex h-7 w-7 items-center justify-center rounded-lg text-white ${
                isDryRun ? 'bg-amber-500' : 'bg-[#327864]'
              }`}
            >
              <LoaderCircle className="h-4 w-4 animate-spin" />
            </span>
          ) : isDone ? (
            <span
              className={`flex h-7 w-7 items-center justify-center rounded-lg text-white ${
                isDryRun ? 'bg-amber-600' : 'bg-[#327864]'
              }`}
            >
              {isDryRun ? <FlaskConical className="h-4 w-4" /> : <CheckCircle2 className="h-4 w-4" />}
            </span>
          ) : (
            <span className="flex h-7 w-7 items-center justify-center rounded-lg bg-[#FC8473] text-white">
              <CircleAlert className="h-4 w-4" />
            </span>
          )}
          <div>
            <p className="text-xs font-bold text-[#4C4256]">
              {isDone
                ? `${completedTitle} in ${elapsedLabel}`
                : isError
                  ? 'Submission Interrupted'
                  : runningTitle}
            </p>
            {serverBreakdownParts.length > 0 && (
              <p className="text-[10.5px] font-medium text-[#536E83]">
                Server telemetry: {serverBreakdownParts.join(' · ')}
              </p>
            )}
          </div>
        </div>

        <div className="flex items-center gap-2">
          <span
            data-testid="live-progress-timer"
            className="inline-flex items-center gap-1 rounded-full border border-gray-200 bg-white px-2.5 py-0.5 font-mono text-[11px] font-bold text-[#4C4256]"
          >
            <Clock className="h-3 w-3 text-[#536E83]" />
            {elapsedLabel}
          </span>
          <span
            data-testid="live-progress-percent"
            className={`rounded-full px-2.5 py-0.5 font-mono text-[11px] font-bold text-white ${
              isError ? 'bg-[#FC8473]' : isDryRun ? 'bg-amber-600' : 'bg-[#327864]'
            }`}
          >
            {state.percent}%
          </span>
        </div>
      </div>

      {/* Smooth Animated Progress Bar */}
      <div className="mt-3 h-2 w-full overflow-hidden rounded-full bg-gray-200/80">
        <div
          className={`h-full rounded-full transition-all duration-300 ease-out ${barColor}`}
          style={{ width: `${state.percent}%` }}
        />
      </div>

      {/* 4 Staged Checklist Rows */}
      <ol className="mt-3 grid grid-cols-1 gap-1.5 sm:grid-cols-2">
        {stages.map((label, idx) => {
          const stepDone = isDone || idx < state.activeStage;
          const stepActive = isRunning && idx === state.activeStage;
          const stepErrored = isError && idx === state.activeStage;
          return (
            <li
              key={label}
              className={`flex items-center gap-2 rounded-lg px-2.5 py-1.5 text-[11.5px] transition ${
                stepDone
                  ? 'bg-[#327864]/8 font-semibold text-[#327864]'
                  : stepActive
                    ? isDryRun
                      ? 'bg-amber-100/80 font-bold text-amber-950'
                      : 'bg-[#A0DDCF]/35 font-bold text-[#4C4256]'
                    : stepErrored
                      ? 'bg-[#FC8473]/15 font-bold text-[#7f1d1d]'
                      : 'text-gray-400'
              }`}
            >
              {stepDone ? (
                <CheckCircle2 className="h-3.5 w-3.5 shrink-0 text-[#327864]" />
              ) : stepActive ? (
                <LoaderCircle
                  className={`h-3.5 w-3.5 shrink-0 animate-spin ${
                    isDryRun ? 'text-amber-600' : 'text-[#327864]'
                  }`}
                />
              ) : stepErrored ? (
                <CircleAlert className="h-3.5 w-3.5 shrink-0 text-[#FC8473]" />
              ) : (
                <span className="flex h-3.5 w-3.5 shrink-0 items-center justify-center rounded-full border border-gray-300 text-[9px] font-bold text-gray-400">
                  {idx + 1}
                </span>
              )}
              <span className="truncate">{label}</span>
            </li>
          );
        })}
      </ol>
    </div>
  );
}
