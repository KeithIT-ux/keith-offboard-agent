/**
 * msalConfig.ts
 * ---------------------------------------------------------------------------
 * Single-tenant Microsoft Entra ID MSAL configuration for the KEITH People &
 * Access Portal using dynamic `window.location.origin` redirect URIs so sign-in
 * works seamlessly across localhost:5173, https://keith-dc01:8765, and
 * https://keith-dc01.kaai.local:8765.
 * ---------------------------------------------------------------------------
 */

import {
  LogLevel,
  PublicClientApplication,
  type AuthenticationResult,
  type Configuration,
} from '@azure/msal-browser';

export const KEITH_TENANT_ID = '0be9ed43-4640-4eb0-a1c9-df1d79ec0b21';
export const KEITH_DEFAULT_CLIENT_ID = 'f08253c0-3d62-48bd-941d-dd11a5f21188';
export const KEITH_PRODUCTION_ORIGIN = 'https://keith-dc01:8765';
export const DEEP_LINK_STORAGE_KEY = 'keith_portal_pending_deep_link';

function readViteClientId(): string {
  try {
    return String(import.meta.env.VITE_CLIENT_ID ?? '').trim() || KEITH_DEFAULT_CLIENT_ID;
  } catch {
    return KEITH_DEFAULT_CLIENT_ID;
  }
}

function readViteTenantId(): string {
  try {
    return String(import.meta.env.VITE_TENANT_ID ?? '').trim() || KEITH_TENANT_ID;
  } catch {
    return KEITH_TENANT_ID;
  }
}

export const KEITH_ENTRA_CLIENT_ID = readViteClientId();
export const KEITH_ENTRA_TENANT_ID = readViteTenantId();

export function getDynamicRedirectUri(): string {
  if (typeof window !== 'undefined' && window.location?.origin) {
    return window.location.origin;
  }
  return KEITH_PRODUCTION_ORIGIN;
}

export function isMsalConfigured(): boolean {
  return Boolean(
    KEITH_ENTRA_CLIENT_ID &&
      KEITH_ENTRA_CLIENT_ID !== '00000000-0000-0000-0000-000000000000',
  );
}

export const msalConfig: Configuration = {
  auth: {
    clientId: KEITH_ENTRA_CLIENT_ID,
    authority: `https://login.microsoftonline.com/${KEITH_ENTRA_TENANT_ID}`,
    redirectUri: getDynamicRedirectUri(),
    postLogoutRedirectUri: getDynamicRedirectUri(),
  },
  cache: {
    cacheLocation: 'localStorage',
  },
  system: {
    loggerOptions: {
      logLevel: LogLevel.Warning,
      piiLoggingEnabled: false,
      loggerCallback: (level, message, containsPii) => {
        if (containsPii) return;
        if (level === LogLevel.Error) console.error('[KEITH SSO]', message);
      },
    },
  },
};

export const msalPca = isMsalConfigured() ? new PublicClientApplication(msalConfig) : null;

let msalBootstrapPromise: Promise<AuthenticationResult | null> | null = null;

/**
 * Initializes MSAL and processes any redirect payload exactly once per page load
 * (safe under React 19 <StrictMode>), restores any pending deep-link query string,
 * and removes `#code=` / `#error=` parameters from the browser address bar.
 */
export function ensureMsalRedirectHandled(): Promise<AuthenticationResult | null> {
  if (!msalPca) return Promise.resolve(null);
  if (!msalBootstrapPromise) {
    msalBootstrapPromise = (async () => {
      await msalPca.initialize();
      const result = await msalPca.handleRedirectPromise();

      if (typeof window !== 'undefined') {
        let restoredSearch = window.location.search || '';
        try {
          const savedDeepLink = window.sessionStorage.getItem(DEEP_LINK_STORAGE_KEY);
          if (savedDeepLink && savedDeepLink.startsWith('?')) {
            restoredSearch = savedDeepLink;
            window.sessionStorage.removeItem(DEEP_LINK_STORAGE_KEY);
          }
        } catch {
          /* ignore storage access errors */
        }

        const hasAuthHash = /(?:^#|&)(?:code|error|state|client_info|session_state)=/i.test(
          window.location.hash || '',
        );
        if (hasAuthHash || restoredSearch !== (window.location.search || '')) {
          const cleanUrl = `${window.location.pathname}${restoredSearch}`;
          window.history.replaceState(null, '', cleanUrl);
        }
      }

      return result;
    })();
  }
  return msalBootstrapPromise;
}
