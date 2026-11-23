/**
 * PortalAuthContext.tsx
 * ---------------------------------------------------------------------------
 * Single-tenant Microsoft Entra ID (MSAL) authentication + RBAC resolution for
 * the KEITH People & Access Portal (@keithteam.com).
 * ---------------------------------------------------------------------------
 */

import {
  useCallback,
  useContext,
  createContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from 'react';
import type { AccountInfo } from '@azure/msal-browser';
import {
  HR_ALLOWLIST,
  IT_ADMIN_ALLOWLIST,
  PORTAL_PROFILES,
  type PortalRole,
  type PortalUser,
} from '../types/portal';
import {
  DEEP_LINK_STORAGE_KEY,
  KEITH_ENTRA_CLIENT_ID,
  KEITH_ENTRA_TENANT_ID,
  KEITH_TENANT_ID,
  ensureMsalRedirectHandled,
  getDynamicRedirectUri,
  isMsalConfigured,
  msalPca,
} from './msalConfig';

export { KEITH_ENTRA_CLIENT_ID, KEITH_ENTRA_TENANT_ID, KEITH_TENANT_ID, isMsalConfigured, msalPca };

const SESSION_STORAGE_KEY = 'keith_portal_session_email';

export function resolveRoleForEmail(email: string): PortalRole | null {
  const clean = (email ?? '').trim().toLowerCase();
  if (!clean.endsWith('@keithteam.com')) return null;
  if (IT_ADMIN_ALLOWLIST.includes(clean)) return 'IT';
  if (HR_ALLOWLIST.includes(clean)) return 'HR';
  return null;
}

export function getInitials(displayName: string, email: string): string {
  const parts = displayName
    .trim()
    .split(/\s+/)
    .filter(Boolean);
  if (parts.length >= 2) {
    return `${parts[0][0]}${parts[parts.length - 1][0]}`.toUpperCase();
  }
  if (parts.length === 1 && parts[0].length >= 2) {
    return parts[0].slice(0, 2).toUpperCase();
  }
  return (email.split('@')[0] || 'KE').slice(0, 2).toUpperCase();
}

export function buildPortalUser(
  email: string,
  authMode: PortalUser['authMode'],
  overrideName?: string,
): PortalUser | null {
  const clean = (email ?? '').trim().toLowerCase();
  const role = resolveRoleForEmail(clean);
  if (!role) return null;
  const profile = PORTAL_PROFILES[clean];
  const displayName = overrideName?.trim() || profile?.displayName || clean.split('@')[0];
  return {
    displayName,
    email: clean,
    role,
    title: profile?.title || (role === 'IT' ? 'IT Administrator' : 'Human Resources'),
    initials: getInitials(displayName, clean),
    authMode,
  };
}

interface PortalAuthContextValue {
  user: PortalUser | null;
  loading: boolean;
  msalConfigured: boolean;
  authError: string | null;
  unauthorizedEmail: string | null;
  signInWithMicrosoft: () => Promise<void>;
  signInWithAllowlistEmail: (email: string) => void;
  signOut: () => Promise<void>;
}

const PortalAuthContext = createContext<PortalAuthContextValue | null>(null);

export function PortalAuthProvider({ children }: { children: ReactNode }) {
  const msalConfigured = isMsalConfigured();
  const [user, setUser] = useState<PortalUser | null>(() => {
    try {
      const saved =
        localStorage.getItem(SESSION_STORAGE_KEY) || sessionStorage.getItem(SESSION_STORAGE_KEY);
      if (saved) return buildPortalUser(saved, msalConfigured ? 'msal' : 'preview');
    } catch {
      /* ignore storage failure */
    }
    return null;
  });
  const [loading, setLoading] = useState<boolean>(msalConfigured);
  const [authError, setAuthError] = useState<string | null>(null);
  const [unauthorizedEmail, setUnauthorizedEmail] = useState<string | null>(null);

  const applyMsalAccount = useCallback((account: AccountInfo | null) => {
    if (!account) return;
    const email = (account.username || '').trim().toLowerCase();
    const built = buildPortalUser(email, 'msal', account.name);
    if (!built) {
      setUnauthorizedEmail(email || 'unknown');
      setUser(null);
      return;
    }
    setUnauthorizedEmail(null);
    setAuthError(null);
    setUser(built);
    try {
      localStorage.setItem(SESSION_STORAGE_KEY, built.email);
      sessionStorage.setItem(SESSION_STORAGE_KEY, built.email);
    } catch {
      /* ignore */
    }
  }, []);

  useEffect(() => {
    if (!msalPca) {
      setLoading(false);
      return;
    }
    let mounted = true;
    (async () => {
      try {
        const redirectResult = await ensureMsalRedirectHandled();
        if (!mounted) return;
        if (redirectResult?.account) {
          msalPca.setActiveAccount(redirectResult.account);
          applyMsalAccount(redirectResult.account);
        } else {
          const active = msalPca.getActiveAccount() ?? msalPca.getAllAccounts()[0] ?? null;
          if (active) applyMsalAccount(active);
        }
      } catch (err) {
        if (!mounted) return;
        const msg = err instanceof Error ? err.message : 'Microsoft sign-in initialization failed.';
        if (/no_token_request_cache_error/i.test(msg)) {
          if (typeof window !== 'undefined' && window.location.hash) {
            window.history.replaceState(null, '', `${window.location.pathname}${window.location.search}`);
          }
          const active = msalPca.getActiveAccount() ?? msalPca.getAllAccounts()[0] ?? null;
          if (active) {
            applyMsalAccount(active);
            return;
          }
        }
        setAuthError(msg);
      } finally {
        if (mounted) setLoading(false);
      }
    })();
    return () => {
      mounted = false;
    };
  }, [applyMsalAccount]);

  const signInWithMicrosoft = useCallback(async () => {
    setAuthError(null);
    setUnauthorizedEmail(null);
    if (!msalPca) {
      setAuthError('Microsoft Entra ID sign-in requires the portal Enterprise App configuration in environment settings.');
      return;
    }
    try {
      setLoading(true);
      if (typeof window !== 'undefined' && window.location.search) {
        try {
          sessionStorage.setItem(DEEP_LINK_STORAGE_KEY, window.location.search);
        } catch {
          /* ignore */
        }
      }
      await ensureMsalRedirectHandled();
      await msalPca.loginRedirect({
        scopes: ['User.Read', 'openid', 'profile', 'email'],
        domainHint: 'keithteam.com',
        prompt: 'select_account',
        redirectUri: getDynamicRedirectUri(),
      });
    } catch (err) {
      setLoading(false);
      setAuthError(err instanceof Error ? err.message : 'Microsoft sign-in failed.');
    }
  }, []);

  const signInWithAllowlistEmail = useCallback((email: string) => {
    setAuthError(null);
    const built = buildPortalUser(email, 'preview');
    if (!built) {
      setUnauthorizedEmail(email);
      setUser(null);
      return;
    }
    setUnauthorizedEmail(null);
    setUser(built);
    try {
      localStorage.setItem(SESSION_STORAGE_KEY, built.email);
      sessionStorage.setItem(SESSION_STORAGE_KEY, built.email);
    } catch {
      /* ignore */
    }
  }, []);

  const signOut = useCallback(async () => {
    try {
      localStorage.removeItem(SESSION_STORAGE_KEY);
      sessionStorage.removeItem(SESSION_STORAGE_KEY);
    } catch {
      /* ignore */
    }
    setUser(null);
    setUnauthorizedEmail(null);
    setAuthError(null);
    if (msalPca) {
      await ensureMsalRedirectHandled().catch(() => null);
      const acct = msalPca.getActiveAccount() ?? msalPca.getAllAccounts()[0];
      if (acct) {
        try {
          await msalPca.logoutRedirect({
            account: acct,
            postLogoutRedirectUri: getDynamicRedirectUri(),
          });
        } catch {
          /* ignore logout error */
        }
      }
    }
  }, []);

  const value = useMemo<PortalAuthContextValue>(
    () => ({
      user,
      loading,
      msalConfigured,
      authError,
      unauthorizedEmail,
      signInWithMicrosoft,
      signInWithAllowlistEmail,
      signOut,
    }),
    [user, loading, msalConfigured, authError, unauthorizedEmail, signInWithMicrosoft, signInWithAllowlistEmail, signOut],
  );

  return <PortalAuthContext.Provider value={value}>{children}</PortalAuthContext.Provider>;
}

export function usePortalAuth(): PortalAuthContextValue {
  const ctx = useContext(PortalAuthContext);
  if (!ctx) throw new Error('usePortalAuth must be used inside PortalAuthProvider');
  return ctx;
}
