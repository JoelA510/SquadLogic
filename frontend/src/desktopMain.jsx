import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import DesktopBuildInfo from './components/chrome/DesktopBuildInfo.jsx';
import DesktopProfileGate from './components/desktop/DesktopProfileGate.jsx';
import DesktopLocalWorkspace from './components/desktop/DesktopLocalWorkspace.jsx';
import Button from './components/ui/Button.jsx';
import ToastHost from './components/ui/ToastHost.jsx';
import { ThemeProvider, useTheme } from './contexts/ThemeContext.jsx';
import { OFFICIAL_SITE_URL } from './env.js';
import './index.css';
import './styles/desktop.css';

/** Shown under the profile screens. An unlocked profile has the same things in its top bar. */
function GateFooter() {
  const { themeMode, toggleThemeMode } = useTheme();
  return (
    <footer className="local-footer">
      <DesktopBuildInfo />
      {OFFICIAL_SITE_URL && (
        <a href={OFFICIAL_SITE_URL} target="_blank" rel="noopener noreferrer">
          Open SquadLogic in your browser
        </a>
      )}
      <Button variant="ghost" size="sm" onClick={toggleThemeMode}>
        {themeMode === 'dark' ? 'Use light theme' : 'Use dark theme'}
      </Button>
    </footer>
  );
}

function DesktopApp() {
  return (
    <div className="local-shell">
      <DesktopProfileGate footer={<GateFooter />}>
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
    </div>
  );
}

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <ThemeProvider>
      <ToastHost>
        <DesktopApp />
      </ToastHost>
    </ThemeProvider>
  </StrictMode>
);
