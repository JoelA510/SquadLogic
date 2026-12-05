import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import DesktopBuildInfo from './components/chrome/DesktopBuildInfo.jsx';
import DesktopProfileGate from './components/desktop/DesktopProfileGate.jsx';
import DesktopLocalWorkspace from './components/desktop/DesktopLocalWorkspace.jsx';
import Button from './components/ui/Button.jsx';
import ToastHost from './components/ui/ToastHost.jsx';
import { ThemeProvider, useTheme } from './contexts/ThemeContext.jsx';
import { invokeDesktop } from './lib/desktopNative.js';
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

async function saveTheme(mode) {
  await invokeDesktop('local_theme_preference', { dark: mode === 'dark' });
}

async function startDesktop() {
  let initialTheme = 'light';
  let readFailed = false;
  try {
    if (await invokeDesktop('local_theme_preference')) initialTheme = 'dark';
  } catch (error) {
    if (!(error instanceof Error)) throw error;
    readFailed = true;
  }
  createRoot(document.getElementById('root')).render(
    <StrictMode>
      <ThemeProvider initialTheme={initialTheme} saveTheme={saveTheme}>
        {readFailed && <p role="status">Could not read the saved theme on this PC.</p>}
        <ToastHost>
          <DesktopApp />
        </ToastHost>
      </ThemeProvider>
    </StrictMode>
  );
}

void startDesktop();
