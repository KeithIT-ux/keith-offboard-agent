import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { broadcastResponseToMainFrame } from '@azure/msal-browser/redirect-bridge';
import './index.css';
import App from './App.tsx';

async function bootstrap() {
  const hash = window.location.hash || '';
  const hasAuthHash = /(?:^#|&)(?:code|error)=/i.test(hash);
  const isPopupOrIframe =
    Boolean(window.opener && window.opener !== window) ||
    window.self !== window.top ||
    (window.name || '').startsWith('msal.');
  const hasMsalSessionKeys = Object.keys(window.sessionStorage).some((k) =>
    k.toLowerCase().includes('msal'),
  );

  // MSAL v5 redirect bridge: forward popup/iframe or orphaned auth responses without mounting <App />
  if (hasAuthHash && (isPopupOrIframe || !hasMsalSessionKeys)) {
    try {
      await broadcastResponseToMainFrame();
      return;
    } catch {
      const cleanUrl = `${window.location.pathname}${window.location.search}`;
      window.history.replaceState(null, '', cleanUrl);
    }
  }

  createRoot(document.getElementById('root')!).render(
    <StrictMode>
      <App />
    </StrictMode>,
  );
}

void bootstrap();
