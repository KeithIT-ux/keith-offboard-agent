/**
 * NoMfaStagingView.tsx
 * ---------------------------------------------------------------------------
 * Dedicated "No-MFA PC Staging" workspace under IT OPERATIONS.
 * Promoted from the bottom of IT Onboarding Queue into a first-class IT page.
 * Preserves all existing staging user rows, refresh logic, permanent exclusion
 * of KB4Admin / Crew 01-24 / service accounts, and Activate MFA actions.
 * ---------------------------------------------------------------------------
 */

import { useMemo, useState } from 'react';
import {
  AlertTriangle,
  CircleCheck,
  FlaskConical,
  LoaderCircle,
  RefreshCw,
  Search,
  ShieldCheck,
  UserCheck,
} from 'lucide-react';
import type { OffboardRunMode } from './KeithOffboardModal';
import type { NoMfaStagingUser, OnboardOptionsResponse } from './KeithOnboardPanel';
import { KEITH_NO_MFA_GROUP_ID } from '../types/portal';
import { filterNoMfaStagingUsers } from '../utils/keithPortalBuilders';

export interface NoMfaStagingViewProps {
  options: OnboardOptionsResponse;
  syncing: boolean;
  runMode: OffboardRunMode;
  activatingMfaEmail: string | null;
  statusBanner: { tone: 'success' | 'error' | 'warn' | 'info'; text: string } | null;
  onRefresh: () => Promise<void>;
  onActivateMfa: (user: NoMfaStagingUser) => Promise<void>;
}

export default function NoMfaStagingView({
  options,
  syncing,
  runMode,
  activatingMfaEmail,
  statusBanner,
  onRefresh,
  onActivateMfa,
}: NoMfaStagingViewProps) {
  const [search, setSearch] = useState('');

  const filteredStagingUsers = useMemo(
    () => filterNoMfaStagingUsers(options.noMfaStagingUsers),
    [options.noMfaStagingUsers],
  );

  const visibleUsers = useMemo(() => {
    const q = search.trim().toLowerCase();
    if (!q) return filteredStagingUsers;
    return filteredStagingUsers.filter((u) =>
      `${u.displayName} ${u.email} ${u.alias ?? ''} ${u.title ?? ''} ${u.department ?? ''}`
        .toLowerCase()
        .includes(q),
    );
  }, [filteredStagingUsers, search]);

  return (
    <div className="min-h-full bg-[#F8FAFC] px-6 py-6" data-testid="no-mfa-staging-view">
      <div className="mx-auto max-w-[1440px] space-y-5">
        {/* Top Header Card */}
        <section
          className="rounded-2xl border border-[#327864]/25 bg-white p-6 shadow-sm"
          data-testid="no-mfa-staging-panel"
        >
          <div className="flex flex-wrap items-start justify-between gap-4">
            <div className="flex items-start gap-3.5">
              <div className="flex h-11 w-11 shrink-0 items-center justify-center rounded-xl bg-[#327864] text-white shadow-sm">
                <ShieldCheck className="h-5 w-5 text-[#A0DDCF]" />
              </div>
              <div>
                <div className="flex flex-wrap items-center gap-2.5">
                  <h2 className="text-lg font-bold text-[#4C4256]">
                    &ldquo;No MFA&rdquo; PC Setup Staging
                  </h2>
                  <span
                    data-testid="no-mfa-pending-count"
                    className={`rounded-full px-2.5 py-0.5 text-xs font-bold ${
                      filteredStagingUsers.length > 0
                        ? 'bg-amber-100 text-amber-800 ring-1 ring-amber-300/60'
                        : 'bg-[#A0DDCF]/50 text-[#1f1b24]'
                    }`}
                  >
                    {filteredStagingUsers.length} Pending PC Setup
                  </span>
                </div>
                <p className="mt-1 max-w-3xl text-xs text-gray-600">
                  New hires remain in the temporary setup group until Internal IT completes PC setup. Once ready,
                  activate MFA to immediately remove them from the exclusion group. Service accounts, Crew 01–24, and{' '}
                  <code className="rounded bg-gray-100 px-1 py-0.5 font-mono text-[11px] text-[#4C4256]">KB4Admin</code>{' '}
                  are permanently excluded.
                </p>
              </div>
            </div>

            <div className="flex flex-wrap items-center gap-2">
              <div className="relative">
                <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-gray-400" />
                <input
                  type="text"
                  value={search}
                  onChange={(e) => setSearch(e.target.value)}
                  placeholder="Filter staged users…"
                  className="rounded-lg border border-gray-300 bg-white py-1.5 pl-9 pr-3 text-xs text-[#1f1b24] focus:border-[#327864] focus:outline-none sm:w-56"
                />
              </div>
              <button
                type="button"
                onClick={() => void onRefresh()}
                disabled={syncing}
                className="inline-flex items-center gap-1.5 rounded-lg border border-gray-300 bg-white px-3 py-1.5 text-xs font-semibold text-[#4C4256] hover:bg-gray-50 disabled:opacity-60"
              >
                <RefreshCw className={`h-3.5 w-3.5 ${syncing ? 'animate-spin' : ''}`} />
                Refresh Staging List
              </button>
            </div>
          </div>

          {runMode === 'DryRun' && (
            <div className="mt-4 flex items-center gap-2 rounded-xl border border-[#536E83]/25 bg-[#536E83]/8 px-3.5 py-2 text-xs font-medium text-[#536E83]">
              <FlaskConical className="h-4 w-4 shrink-0" />
              <span>
                <strong>Dry-Run Mode:</strong> Clicking <em>Activate MFA</em> simulates removal locally without modifying Entra ID group membership.
              </span>
            </div>
          )}

          {statusBanner && (
            <div
              data-testid="no-mfa-status-banner"
              className={`mt-4 flex items-center gap-2 rounded-xl border px-3.5 py-2.5 text-xs font-semibold ${
                statusBanner.tone === 'error'
                  ? 'border-red-200 bg-red-50 text-red-700'
                  : statusBanner.tone === 'warn'
                    ? 'border-amber-300 bg-amber-50 text-amber-950'
                    : statusBanner.tone === 'success'
                      ? 'border-[#327864]/30 bg-[#327864]/10 text-[#24584a]'
                      : 'border-gray-200 bg-gray-50 text-[#4C4256]'
              }`}
            >
              {statusBanner.tone === 'error' ? (
                <AlertTriangle className="h-4 w-4 shrink-0 text-red-600" />
              ) : statusBanner.tone === 'warn' ? (
                <FlaskConical className="h-4 w-4 shrink-0 text-amber-600" />
              ) : (
                <CircleCheck className="h-4 w-4 shrink-0" />
              )}
              <span>{statusBanner.text}</span>
            </div>
          )}

          {/* Staging List */}
          <div className="mt-5">
            {visibleUsers.length === 0 ? (
              <div className="rounded-xl border border-dashed border-gray-300 bg-[#F8FAFC] px-6 py-12 text-center">
                <div className="mx-auto flex h-12 w-12 items-center justify-center rounded-2xl bg-[#327864]/10 text-[#327864]">
                  <ShieldCheck className="h-6 w-6" />
                </div>
                <h3 className="mt-3 text-sm font-bold text-[#4C4256]">
                  {filteredStagingUsers.length === 0
                    ? 'All Clear — No New Hires Awaiting MFA Activation'
                    : 'No Staged Users Match Your Search'}
                </h3>
                <p className="mt-1 text-xs text-gray-500">
                  {filteredStagingUsers.length === 0
                    ? 'No staged human new hires are currently in the temporary "No MFA" setup group.'
                    : 'Try clearing your search filter to see all staged users.'}
                </p>
              </div>
            ) : (
              <div className="overflow-hidden rounded-xl border border-gray-200 bg-white">
                <div className="overflow-x-auto">
                  <table className="w-full text-left text-xs">
                    <thead className="border-b border-gray-200 bg-[#4C4256] text-[11px] font-bold uppercase tracking-wide text-white">
                      <tr>
                        <th className="px-4 py-3">Employee</th>
                        <th className="px-4 py-3">KEITH Email</th>
                        <th className="px-4 py-3">Title &amp; Department</th>
                        <th className="px-4 py-3 text-right">Action</th>
                      </tr>
                    </thead>
                    <tbody className="divide-y divide-gray-100">
                      {visibleUsers.map((u) => {
                        const busy = activatingMfaEmail === u.email;
                        return (
                          <tr key={u.email} className="hover:bg-[#F8FAFC]">
                            <td className="px-4 py-3 font-bold text-[#4C4256]">{u.displayName}</td>
                            <td className="px-4 py-3 font-mono text-gray-700">{u.email}</td>
                            <td className="px-4 py-3 text-gray-600">
                              {[u.title, u.department].filter(Boolean).join(' · ') || 'New Hire'}
                            </td>
                            <td className="whitespace-nowrap px-4 py-3 text-right">
                              <button
                                type="button"
                                onClick={() => void onActivateMfa(u)}
                                disabled={busy || Boolean(activatingMfaEmail)}
                                data-testid={`activate-mfa-btn-${u.email}`}
                                className="inline-flex items-center gap-1.5 rounded-lg bg-[#327864] px-3.5 py-1.5 text-xs font-bold text-white shadow-xs transition hover:bg-[#286352] disabled:cursor-not-allowed disabled:opacity-60"
                              >
                                {busy ? (
                                  <>
                                    <LoaderCircle className="h-3.5 w-3.5 animate-spin" />
                                    Activating MFA &amp; verifying in Entra…
                                  </>
                                ) : (
                                  <>
                                    <UserCheck className="h-3.5 w-3.5" />
                                    Activate MFA (Remove from No MFA)
                                  </>
                                )}
                              </button>
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              </div>
            )}
          </div>

          <div className="mt-4 flex flex-wrap items-center justify-between gap-2 border-t border-gray-100 pt-3 text-[11px] text-gray-400">
            <span>
              Staging Group ID: <code className="font-mono text-gray-500">{KEITH_NO_MFA_GROUP_ID}</code>
            </span>
            <span>KB4Admin, Crew 01–24 &amp; Service Accounts Permanently Excluded</span>
          </div>
        </section>
      </div>
    </div>
  );
}
