import React, { createContext, useContext, useEffect, useRef, useState } from 'react';

/**
 * App settings context.
 *
 * The website stores its theme in localStorage (`sl-theme`); the desktop
 * supplies the Windows account's preference. Both reflect it on <html>, which the
 * `[data-theme='dark']` token block in index.css responds to. Light is the
 * default; no attribute is set for light so the :root tokens apply as-is.
 *
 * The league / timezone fields are legacy state retained from the
 * pre-redesign provider; OrganizationContext is the canonical source for
 * org/season data and these fields are slated for removal. The free-text season label that
 * lived here went with its control (Phase E3b): a season's name is written by the audited season
 * RPCs and the selected season is stored by id (`utils/seasonSelection.js`).
 */
const ThemeContext = createContext(null);

const THEME_STORAGE_KEY = 'sl-theme';

function getStoredTheme() {
  const stored = localStorage.getItem(THEME_STORAGE_KEY);
  return stored === 'dark' ? 'dark' : 'light';
}

export const useTheme = () => {
  const context = useContext(ThemeContext);
  if (!context) {
    throw new Error('useTheme must be used within a ThemeProvider');
  }
  return context;
};

/**
 * @param {{ children: React.ReactNode, initialTheme?: string,
 * saveTheme?: (mode: string) => Promise<void> }} props
 */
export const ThemeProvider = ({ children, initialTheme, saveTheme }) => {
  const [themeMode, setMode] = useState(() => initialTheme ?? getStoredTheme());
  const [saveFailed, setSaveFailed] = useState(false);
  const committed = useRef(themeMode);
  const pending = useRef(Promise.resolve());

  useEffect(() => {
    if (themeMode === 'dark') {
      document.documentElement.dataset.theme = 'dark';
    } else {
      delete document.documentElement.dataset.theme;
    }
    if (!saveTheme) localStorage.setItem(THEME_STORAGE_KEY, themeMode);
  }, [themeMode, saveTheme]);

  const setThemeMode = (update) => {
    if (!saveTheme) return setMode(update);
    // Rapid keyboard activations must toggle the last saved choice in order.
    pending.current = pending.current.then(async () => {
      const next = typeof update === 'function' ? update(committed.current) : update;
      try {
        await saveTheme(next);
      } catch (error) {
        if (!(error instanceof Error)) throw error;
        setSaveFailed(true);
        return;
      }
      committed.current = next;
      setMode(next);
      setSaveFailed(false);
    });
  };

  const toggleThemeMode = () => {
    setThemeMode((mode) => (mode === 'dark' ? 'light' : 'dark'));
  };

  const [leagueName, setLeagueName] = useState(() => {
    return localStorage.getItem('squadlogic-league-name') || 'My Youth League';
  });

  const [timezone, setTimezone] = useState(() => {
    return localStorage.getItem('squadlogic-timezone') || 'UTC';
  });

  const updateLeagueName = (name) => {
    setLeagueName(name);
    localStorage.setItem('squadlogic-league-name', name);
  };

  const updateTimezone = (tz) => {
    setTimezone(tz);
    localStorage.setItem('squadlogic-timezone', tz);
  };

  return (
    <ThemeContext.Provider
      value={{
        themeMode,
        setThemeMode,
        toggleThemeMode,
        leagueName,
        updateLeagueName,
        timezone,
        updateTimezone,
      }}
    >
      {saveFailed && (
        <p role="alert">Could not save the theme on this PC. Try the theme switch again.</p>
      )}
      {children}
    </ThemeContext.Provider>
  );
};
