/**
 * PortalSidebar.tsx
 * ---------------------------------------------------------------------------
 * Executive collapsible left command sidebar (268px expanded / 72px icon rail)
 * for KEITH People & Access Portal.
 * Strictly cloaks IT OPERATIONS & GOVERNANCE sections from DOM when
 * effectiveRole !== 'IT'.
 * ---------------------------------------------------------------------------
 */

import {
  CalendarCheck2,
  ClipboardList,
  Database,
  HardDrive,
  Lock,
  LogOut,
  PanelLeftClose,
  PanelLeftOpen,
  ShieldCheck,
  UserCheck,
  UserCog,
  UserMinus,
  UserPlus,
} from 'lucide-react';
import type { PortalRole, PortalTabId, PortalUser } from '../types/portal';

export interface PortalSidebarProps {
  currentUser: PortalUser;
  effectiveRole: PortalRole;
  activeTab: PortalTabId;
  collapsed: boolean;
  onToggleCollapse: () => void;
  onSelectTab: (tab: PortalTabId) => void;
  onSignOut: () => void;
  pendingHandoffCount: number;
  noMfaStagingCount: number;
  activeTempLeaveCount?: number;
}

interface SidebarNavItem {
  id: PortalTabId;
  label: string;
  icon: typeof UserPlus;
  badge?: number;
  badgeTone?: 'amber' | 'emerald';
  accent?: 'coral';
}

function KeithGeometricMark() {
  return (
    <div
      className="flex h-9 w-9 shrink-0 items-center justify-center rounded-xl bg-gradient-to-br from-[#327864] to-[#238C68] shadow-md ring-1 ring-[#A0DDCF]/35"
      aria-hidden="true"
    >
      <svg viewBox="0 0 24 24" className="h-5 w-5" fill="none">
        <rect x="4" y="4" width="3.5" height="16" rx="1" fill="#FFFFFF" />
        <path d="M9.5 12L17.5 4H20.5L13 11.75L20.75 20H17.5L9.5 12Z" fill="#A0DDCF" />
      </svg>
    </div>
  );
}

export default function PortalSidebar({
  currentUser,
  effectiveRole,
  activeTab,
  collapsed,
  onToggleCollapse,
  onSelectTab,
  onSignOut,
  pendingHandoffCount,
  noMfaStagingCount,
  activeTempLeaveCount = 0,
}: PortalSidebarProps) {
  const showItSections = effectiveRole === 'IT';

  const hrItems: SidebarNavItem[] = [
    { id: 'hr-new-hire', label: 'New Hire Request', icon: UserPlus },
    { id: 'hr-history', label: 'Submitted Hires & Dates', icon: CalendarCheck2 },
    { id: 'profile-change', label: 'Profile & Status Change', icon: UserCog },
    {
      id: 'temp-leave',
      label: 'Temporary Leave',
      icon: Lock,
      badge: activeTempLeaveCount,
      badgeTone: 'amber',
    },
    {
      id: 'offboard',
      label: 'Employee Offboarding',
      icon: UserMinus,
      accent: 'coral',
    },
  ];

  const itOperationItems: SidebarNavItem[] = [
    {
      id: 'it-queue',
      label: 'IT Onboarding Queue',
      icon: UserCheck,
      badge: pendingHandoffCount,
      badgeTone: 'amber',
    },
    {
      id: 'no-mfa',
      label: 'No-MFA PC Staging',
      icon: ShieldCheck,
      badge: noMfaStagingCount,
      badgeTone: 'emerald',
    },
    {
      id: 'drive-access',
      label: 'Network Drive Access',
      icon: HardDrive,
    },
    {
      id: 'lifecycle-db',
      label: 'Lifecycle Database',
      icon: Database,
    },
  ];

  const governanceItems: SidebarNavItem[] = [
    { id: 'it-history', label: 'Audit Ledger & History', icon: ClipboardList },
  ];

  const renderItem = (item: SidebarNavItem) => {
    const Icon = item.icon;
    const isActive =
      activeTab === item.id || (item.id === 'hr-new-hire' && activeTab === 'hr-form');
    const isCoral = item.accent === 'coral';
    const hasBadge = typeof item.badge === 'number';
    const badgeActive = hasBadge && item.badge! > 0;

    return (
      <button
        key={item.id}
        type="button"
        onClick={() => onSelectTab(item.id)}
        data-testid={`nav-${item.id}`}
        title={collapsed ? item.label : undefined}
        aria-current={isActive ? 'page' : undefined}
        className={`group relative flex w-full items-center rounded-xl transition-all duration-150 ${
          collapsed ? 'justify-center px-0 py-2.5' : 'justify-between gap-2.5 px-3 py-2.5'
        } ${
          isActive
            ? isCoral
              ? 'bg-gradient-to-r from-[#327864] to-[#238C68] text-white shadow-sm ring-1 ring-[#FC8473]/70'
              : 'bg-gradient-to-r from-[#327864] to-[#238C68] text-white shadow-sm ring-1 ring-[#A0DDCF]/35'
            : 'text-slate-300 hover:bg-white/[0.06] hover:text-white'
        }`}
      >
        <span className={`flex min-w-0 items-center ${collapsed ? 'justify-center' : 'gap-2.5'}`}>
          <Icon
            className={`h-[18px] w-[18px] shrink-0 transition-colors ${
              isActive
                ? isCoral
                  ? 'text-[#FFD4CE]'
                  : 'text-[#A0DDCF]'
                : isCoral
                  ? 'text-[#FC8473] group-hover:text-[#ff9c8e]'
                  : 'text-slate-400 group-hover:text-[#A0DDCF]'
            }`}
          />
          {!collapsed && (
            <span className="truncate text-[13px] font-semibold tracking-tight">
              {item.label}
            </span>
          )}
        </span>

        {!collapsed && hasBadge && (
          <span
            data-testid={`nav-badge-${item.id}`}
            className={`inline-flex min-w-[22px] shrink-0 items-center justify-center rounded-full px-1.5 py-0.5 text-[11px] font-bold leading-none ${
              badgeActive
                ? item.badgeTone === 'amber'
                  ? 'bg-amber-400/20 text-amber-300 ring-1 ring-amber-400/40'
                  : isActive
                    ? 'bg-[#A0DDCF] text-[#12101A]'
                    : 'bg-[#327864]/35 text-[#A0DDCF] ring-1 ring-[#A0DDCF]/30'
                : isActive
                  ? 'bg-black/25 text-white/80'
                  : 'bg-white/[0.07] text-slate-400'
            }`}
          >
            {item.badge}
          </span>
        )}

        {collapsed && badgeActive && (
          <span
            className={`absolute right-2 top-1.5 h-2 w-2 rounded-full ring-2 ring-[#15131E] ${
              item.badgeTone === 'amber' ? 'bg-amber-400' : 'bg-[#A0DDCF]'
            }`}
          />
        )}
      </button>
    );
  };

  return (
    <aside
      data-testid="portal-sidebar"
      aria-label="Portal Navigation"
      className={`sticky top-0 z-40 flex h-screen shrink-0 flex-col border-r border-white/[0.08] bg-gradient-to-b from-[#181622] to-[#12101A] text-white transition-[width] duration-200 ease-out ${
        collapsed ? 'w-[72px]' : 'w-[268px]'
      }`}
    >
      {/* Brand Header */}
      <div
        className={`flex h-14 shrink-0 items-center border-b border-white/[0.08] ${
          collapsed ? 'justify-center px-2' : 'justify-between gap-2 px-4'
        }`}
      >
        {!collapsed && (
          <div className="flex min-w-0 items-center gap-2.5">
            <KeithGeometricMark />
            <div className="min-w-0 leading-tight">
              <div className="text-[14px] font-extrabold tracking-wider text-white">KEITH</div>
              <div className="truncate text-[11px] font-medium text-[#A0DDCF]/90">
                People &amp; Access Portal
              </div>
            </div>
          </div>
        )}

        <button
          type="button"
          onClick={onToggleCollapse}
          data-testid="sidebar-collapse-toggle"
          aria-label={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
          title={collapsed ? 'Expand sidebar' : 'Collapse sidebar'}
          className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-lg border border-white/[0.08] bg-white/[0.04] text-slate-300 transition hover:bg-white/[0.1] hover:text-white"
        >
          {collapsed ? (
            <PanelLeftOpen className="h-4 w-4" />
          ) : (
            <PanelLeftClose className="h-4 w-4" />
          )}
        </button>
      </div>

      {/* Navigation Sections */}
      <nav
        data-testid="portal-nav-tabs"
        className="flex-1 space-y-5 overflow-y-auto px-3 py-4"
      >
        {/* HR WORKSPACE — Visible to BOTH HR and IT */}
        <div data-testid="sidebar-section-hr">
          {!collapsed ? (
            <p className="mb-2 px-3 text-[10px] font-bold uppercase tracking-[0.14em] text-slate-400/90">
              HR Workspace
            </p>
          ) : (
            <div className="mx-auto mb-2 h-px w-6 bg-white/10" aria-hidden="true" />
          )}
          <div className="space-y-1">{hrItems.map(renderItem)}</div>
        </div>

        {/* IT OPERATIONS — Rendered in DOM ONLY when effectiveRole === 'IT' */}
        {showItSections && (
          <div data-testid="sidebar-section-it">
            {!collapsed ? (
              <p className="mb-2 px-3 text-[10px] font-bold uppercase tracking-[0.14em] text-slate-400/90">
                IT Operations
              </p>
            ) : (
              <div className="mx-auto mb-2 h-px w-6 bg-white/10" aria-hidden="true" />
            )}
            <div className="space-y-1">{itOperationItems.map(renderItem)}</div>
          </div>
        )}

        {/* GOVERNANCE — Rendered in DOM ONLY when effectiveRole === 'IT' */}
        {showItSections && (
          <div data-testid="sidebar-section-governance">
            {!collapsed ? (
              <p className="mb-2 px-3 text-[10px] font-bold uppercase tracking-[0.14em] text-slate-400/90">
                Governance
              </p>
            ) : (
              <div className="mx-auto mb-2 h-px w-6 bg-white/10" aria-hidden="true" />
            )}
            <div className="space-y-1">{governanceItems.map(renderItem)}</div>
          </div>
        )}
      </nav>

      {/* Pinned User Identity Footer */}
      <div className="shrink-0 border-t border-white/[0.08] bg-black/20 p-3">
        {collapsed ? (
          <div className="flex flex-col items-center gap-2.5">
            <div
              title={`${currentUser.displayName} (${effectiveRole === 'IT' ? 'IT ADMIN' : 'HR TEAM'}) · ${currentUser.email}`}
              className={`flex h-9 w-9 items-center justify-center rounded-full text-xs font-extrabold shadow-xs ${
                effectiveRole === 'IT'
                  ? 'bg-[#327864] text-white ring-2 ring-[#A0DDCF]/50'
                  : 'bg-[#A0DDCF] text-[#12101A]'
              }`}
            >
              {currentUser.initials}
            </div>
            <button
              type="button"
              onClick={onSignOut}
              title="Sign Out"
              aria-label="Sign Out"
              className="inline-flex h-8 w-8 items-center justify-center rounded-lg border border-white/[0.1] bg-white/[0.05] text-slate-300 transition hover:bg-white/[0.12] hover:text-white"
            >
              <LogOut className="h-3.5 w-3.5" />
            </button>
          </div>
        ) : (
          <div className="space-y-2.5">
            <div className="flex items-start gap-2.5">
              <div
                className={`mt-0.5 flex h-9 w-9 shrink-0 items-center justify-center rounded-full text-xs font-extrabold shadow-xs ${
                  effectiveRole === 'IT'
                    ? 'bg-[#327864] text-white ring-2 ring-[#A0DDCF]/50'
                    : 'bg-[#A0DDCF] text-[#12101A]'
                }`}
              >
                {currentUser.initials}
              </div>
              <div className="min-w-0 flex-1">
                <div
                  data-testid="auth-display-name"
                  className="whitespace-nowrap text-[13.5px] font-bold leading-snug text-white"
                >
                  {currentUser.displayName}
                </div>
                <div className="mt-1 flex items-center gap-1.5">
                  <span
                    data-testid="auth-role-pill"
                    className={`inline-flex whitespace-nowrap rounded-full px-2 py-0.5 text-[10px] font-bold uppercase tracking-wider leading-none ${
                      effectiveRole === 'IT'
                        ? 'bg-[#A0DDCF] text-[#12101A]'
                        : 'bg-[#536E83] text-white'
                    }`}
                  >
                    {effectiveRole === 'IT' ? 'IT ADMIN' : 'HR TEAM'}
                  </span>
                </div>
              </div>
            </div>

            <p
              data-testid="auth-email"
              className="truncate font-mono text-[11px] text-slate-400"
              title={currentUser.email}
            >
              {currentUser.email}
            </p>

            <button
              type="button"
              onClick={onSignOut}
              className="flex w-full items-center justify-center gap-2 whitespace-nowrap rounded-lg border border-white/[0.12] bg-white/[0.06] px-3 py-1.5 text-xs font-semibold text-slate-200 transition hover:bg-white/[0.14] hover:text-white"
            >
              <LogOut className="h-3.5 w-3.5 shrink-0" />
              <span>Sign Out</span>
            </button>
          </div>
        )}
      </div>
    </aside>
  );
}
