import { StrictMode, useEffect, useState } from 'react';
import { createRoot } from 'react-dom/client';
import DesktopBuildInfo from './components/chrome/DesktopBuildInfo.jsx';
import DesktopProfileGate from './components/desktop/DesktopProfileGate.jsx';
import DesktopLocalWorkspace from './components/desktop/DesktopLocalWorkspace.jsx';
import Button from './components/ui/Button.jsx';
import { OFFICIAL_SITE_URL } from './env.js';
import './index.css';
import './styles/desktop.css';

function DesktopApp() {
  const [dark, setDark] = useState(() => window.matchMedia('(prefers-color-scheme: dark)').matches);
  useEffect(() => {
    document.documentElement.dataset.theme = dark ? 'dark' : 'light';
  }, [dark]);
  return (
    <div className="local-shell">
      <DesktopProfileGate>
        {({ profile, session }, lock, changeLock) => (
          <DesktopLocalWorkspace
            key={session}
            profile={profile}
            session={session}
            lock={lock}
            changeLock={changeLock}
          />
        )}
      </DesktopProfileGate>
      <footer className="local-footer">
        <DesktopBuildInfo />
        {OFFICIAL_SITE_URL && (
          <a href={OFFICIAL_SITE_URL} target="_blank" rel="noopener noreferrer">
            Open SquadLogic in your browser
          </a>
        )}
        <Button variant="ghost" size="sm" onClick={() => setDark(!dark)}>
          {dark ? 'Use light theme' : 'Use dark theme'}
        </Button>
      </footer>
    </div>
  );
}

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <DesktopApp />
  </StrictMode>
);
