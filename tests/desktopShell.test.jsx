import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { MemoryRouter } from 'react-router-dom';
import axe from 'axe-core';
import DesktopLocalWorkspace from '../frontend/src/components/desktop/DesktopLocalWorkspace.jsx';
import DesktopLeagueSeason from '../frontend/src/components/desktop/DesktopLeagueSeason.jsx';
import { ThemeProvider } from '../frontend/src/contexts/ThemeContext.jsx';
import {
  DESKTOP_NAV,
  DESKTOP_SECTIONS,
  DESKTOP_START_PATH,
} from '../frontend/src/constants/desktopNavigation.js';

// The shell of the offline desktop workspace: the web workspace's top bar and drawer around the
// local league list and one open league. Section contents are covered by their own tests; here a
// section is whatever its page heading says it is.

const mocks = vi.hoisted(() => ({ league: null }));

vi.mock('../frontend/src/lib/desktopNative.js', () => ({
  invokeDesktop: vi.fn(async () => {
    throw new Error('The native layer is not part of this test.');
  }),
}));
vi.mock('../frontend/src/lib/localLeagueClient.js', () => ({
  createLocalLeagueClient: () => mocks.league,
}));

const league = {
  id: 'd7a9c2ea-af81-44b4-be8c-b3a50f38a882',
  name: 'Sample League',
  seasonName: 'Fall',
  seasonYear: 2026,
  revision: 4,
  status: 'draft',
};
const snapshot = { league, divisions: [], players: [], teams: [], runs: [] };
const profile = { id: '600beae6-234d-45bd-a288-2e96c80719de', name: 'Robin Vale' };

const leagueClient = () => {
  const client = {
    listLeagues: vi.fn().mockResolvedValue([league]),
    readLeague: vi.fn().mockResolvedValue(snapshot),
  };
  client.forSeason = () => client;
  return client;
};

// A section's own client: every call stays pending, so the section renders and waits.
const pending = new Proxy({}, { get: () => () => new Promise(() => {}) });

/** @type {import('axe-core').RunOptions} */
const WCAG = {
  runOnly: { type: 'tag', values: ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa'] },
  // jsdom draws no colours. Contrast is checked on the installed build.
  rules: { 'color-contrast': { enabled: false } },
};

beforeEach(() => {
  localStorage.clear();
  delete document.documentElement.dataset.theme;
  mocks.league = leagueClient();
});

function workspace(lock = vi.fn()) {
  return render(
    <ThemeProvider>
      <DesktopLocalWorkspace profile={profile} session="session" lock={lock} changeLock={vi.fn()} />
    </ThemeProvider>
  );
}

function season(extra = {}) {
  return render(
    <ThemeProvider>
      {' '}
      <MemoryRouter initialEntries={[DESKTOP_START_PATH]}>
        <DesktopLeagueSeason
          leagueId={league.id}
          profile={profile}
          client={mocks.league}
          facilityClient={pending}
          scheduleClient={pending}
          {...extra}
        />
      </MemoryRouter>
    </ThemeProvider>
  );
}

describe('the desktop navigation list', () => {
  it('gives every section its own path and opens on one of them', () => {
    const paths = DESKTOP_SECTIONS.map((section) => section.path);
    expect(new Set(paths).size).toBe(paths.length);
    expect(paths).toContain(DESKTOP_START_PATH);
    expect(
      DESKTOP_NAV.every(
        (node) => node.type === 'item' || (node.type === 'group' && node.items.length > 0)
      )
    ).toBe(true);
  });
});

describe('the workspace before a league is open', () => {
  it('shows the league list with no drawer, and the profile actions in the account menu', async () => {
    const lock = vi.fn();
    workspace(lock);
    expect(await screen.findByRole('heading', { level: 1, name: 'Local leagues' })).toBeVisible();
    expect(screen.queryByRole('navigation', { name: 'Primary' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Hamburger Menu' })).toBeNull();
    expect(screen.queryByRole('button', { name: /^Active League/ })).toBeNull();
    expect(screen.getByRole('button', { name: 'Sync a league' })).toBeVisible();

    fireEvent.click(screen.getByRole('button', { name: 'Account menu for Robin Vale, RV' }));
    const menu = screen.getByRole('menu');
    expect(within(menu).getByText('Local profile')).toBeVisible();
    expect(
      within(menu)
        .getAllByRole('menuitem')
        .map((item) => item.textContent)
    ).toEqual(['Organization connections', 'Profile settings', 'Lock profile']);
    fireEvent.click(within(menu).getByRole('menuitem', { name: 'Lock profile' }));
    expect(lock).toHaveBeenCalledTimes(1);
  });

  it('remembers the chosen theme', async () => {
    const first = workspace();
    await screen.findByRole('heading', { name: 'Local leagues' });
    fireEvent.click(screen.getByRole('button', { name: 'Switch to dark mode' }));
    expect(document.documentElement.dataset.theme).toBe('dark');
    expect(localStorage.getItem('sl-theme')).toBe('dark');
    first.unmount();

    workspace();
    expect(await screen.findByRole('button', { name: 'Switch to light mode' })).toBeVisible();
    expect(document.documentElement.dataset.theme).toBe('dark');
  });

  it('retries a failed native save and orders consecutive toggles without storing desktop state in the WebView', async () => {
    const save = vi.fn().mockRejectedValueOnce(new Error('Disk full')).mockResolvedValue(undefined);
    render(
      <ThemeProvider initialTheme="dark" saveTheme={save}>
        <DesktopLocalWorkspace
          profile={profile}
          session="session"
          lock={vi.fn()}
          changeLock={vi.fn()}
        />
      </ThemeProvider>
    );
    const toggle = await screen.findByRole('button', { name: 'Switch to light mode' });
    fireEvent.click(toggle);
    expect(await screen.findByRole('alert')).toHaveTextContent('Could not save the theme');
    expect(toggle).toHaveAccessibleName('Switch to light mode');
    fireEvent.click(toggle);
    fireEvent.click(toggle);
    await waitFor(() => expect(save.mock.calls).toEqual([['light'], ['light'], ['dark']]));
    expect(screen.queryByText(/could not save the theme/i)).toBeNull();
    expect(toggle).toHaveAccessibleName('Switch to light mode');
    expect(localStorage.getItem('sl-theme')).toBeNull();
  });
});

describe('the workspace with a league open', () => {
  it('names the league in the top bar and returns to the list from there', async () => {
    workspace();
    fireEvent.click(await screen.findByRole('button', { name: 'Sample League' }));
    expect(await screen.findByRole('heading', { level: 1, name: 'Home' })).toBeVisible();
    expect(screen.getByRole('navigation', { name: 'Primary' })).toBeVisible();
    expect(screen.queryByRole('button', { name: 'Sync a league' })).toBeNull();

    fireEvent.click(screen.getByRole('button', { name: 'Active League: Sample League' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'All local leagues' }));
    expect(await screen.findByRole('heading', { level: 1, name: 'Local leagues' })).toBeVisible();
    expect(screen.queryByRole('navigation', { name: 'Primary' })).toBeNull();
  });

  it('opens a league at its first section even after another section was left open', async () => {
    workspace();
    fireEvent.click(await screen.findByRole('button', { name: 'Sample League' }));
    fireEvent.click(await screen.findByRole('link', { name: 'Season settings' }));
    expect(screen.getByRole('heading', { level: 1, name: 'Season settings' })).toBeVisible();
    fireEvent.click(screen.getByRole('button', { name: 'Active League: Sample League' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'All local leagues' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Sample League' }));
    expect(await screen.findByRole('heading', { level: 1, name: 'Home' })).toBeVisible();
  });
});

describe('the open league', () => {
  it('offers only the sections this profile can use', async () => {
    season();
    const nav = await screen.findByRole('navigation', { name: 'Primary' });
    expect(
      within(nav)
        .getAllByRole('link')
        .map((link) => link.textContent)
    ).toEqual([
      'Home',
      'Teams',
      'Practices',
      'Games',
      'Fields and availability',
      'Import',
      'Season settings',
    ]);
  });

  it('opens the matching import review for each available file type', async () => {
    season({ peopleClient: pending, scheduleImportClient: pending });
    const nav = await screen.findByRole('navigation', { name: 'Primary' });
    fireEvent.click(within(nav).getByRole('link', { name: 'Import' }));
    const kind = await screen.findByRole('combobox', { name: 'What are you importing?' });
    expect(
      within(kind)
        .getAllByRole('option')
        .map((option) => option.getAttribute('value'))
    ).toEqual(['players', 'weekly-fields', 'coaches', 'evaluations', 'practices', 'games']);
    for (const [value, heading] of [
      ['weekly-fields', 'Weekly field availability'],
      ['coaches', 'Coach registrations'],
      ['evaluations', 'Player evaluations'],
      ['practices', 'Import practices from a file'],
      ['games', 'Import games from a file'],
      ['players', 'Player registrations'],
    ]) {
      fireEvent.change(kind, { target: { value } });
      expect(await screen.findByRole('heading', { name: heading })).toBeVisible();
      expect(document.querySelectorAll('input[type="file"]')).toHaveLength(1);
    }
  });

  it('reaches every section from the drawer, by keyboard, and marks the current one', async () => {
    season({
      peopleClient: pending,
      reportClient: pending,
      archive: pending,
      onSync: vi.fn(),
      sharingClient: pending,
      terminalClient: pending,
    });
    const nav = await screen.findByRole('navigation', { name: 'Primary' });
    await screen.findByRole('heading', { level: 1, name: 'Home' });
    const links = within(nav).getAllByRole('link');
    expect(links.map((link) => link.textContent)).toEqual(
      DESKTOP_SECTIONS.map((section) => section.label)
    );
    for (const link of links) {
      // A link is a tab stop and Enter follows it. jsdom follows a link on click only.
      expect(link).not.toHaveAttribute('tabindex', '-1');
      link.focus();
      expect(link).toHaveFocus();
      fireEvent.click(link);
      expect(link).toHaveAttribute('aria-current', 'page');
      expect(within(nav).getAllByRole('link', { current: 'page' })).toHaveLength(1);
      expect(
        await screen.findByRole('heading', { level: 1, name: link.textContent })
      ).toBeVisible();
    }
  });

  it('keeps the league and season in view on every section', async () => {
    season();
    const name = await screen.findByText('Sample League');
    expect(name).toHaveAttribute('data-league-id', league.id);
    expect(name.parentElement).toHaveTextContent(
      'Sample League · Fall · 2026 · 0 registered players · draft'
    );
    fireEvent.click(screen.getByRole('link', { name: 'Season settings' }));
    expect(await screen.findByText('Sample League')).toHaveAttribute('data-league-id', league.id);
  });

  it('opens organization sync and local league access from their sections', async () => {
    const onSync = vi.fn();
    season({ onSync, sharingClient: pending });
    fireEvent.click(await screen.findByRole('link', { name: 'Organization sync' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Open organization sync' }));
    expect(onSync).toHaveBeenCalledWith(league);
    fireEvent.click(screen.getByRole('link', { name: 'Local league access' }));
    expect(await screen.findByRole('button', { name: 'Manage local league access' })).toBeVisible();
  });
});

describe('accessibility of the shell', () => {
  it.each(['light', 'dark'])(
    'checks the import, export and league file screens in %s',
    async (theme) => {
      localStorage.setItem('sl-theme', theme);
      const { container } = season({
        peopleClient: pending,
        reportClient: pending,
        archive: vi.fn(),
      });
      const nav = await screen.findByRole('navigation', { name: 'Primary' });
      for (const [section, control] of [
        ['Import', 'Registration file'],
        ['Reports and exports', 'Team rosters'],
        ['League file', 'Export league file'],
      ]) {
        fireEvent.click(within(nav).getByRole('link', { name: section }));
        if (section === 'League file') await screen.findByRole('button', { name: control });
        else await screen.findByLabelText(control);
        expect(document.documentElement.dataset.theme ?? 'light').toBe(theme);
        const results = await axe.run(container, WCAG);
        expect(results.passes.length).toBeGreaterThan(0);
        expect(results.violations.map((v) => v.id)).toEqual([]);
      }
    }
  );
  it.each(['light', 'dark'])('axe finds no violation in the %s theme', async (theme) => {
    localStorage.setItem('sl-theme', theme);
    const { container } = workspace();
    await screen.findByRole('heading', { level: 1, name: 'Local leagues' });
    let results = await axe.run(container, WCAG);
    expect(results.passes.length).toBeGreaterThan(0);
    expect(results.violations.map((v) => `${v.id}: ${v.help}`)).toEqual([]);

    fireEvent.click(screen.getByRole('button', { name: 'Sample League' }));
    await screen.findByRole('heading', { level: 1, name: 'Home' });
    results = await axe.run(container, WCAG);
    expect(results.violations.map((v) => `${v.id}: ${v.help}`)).toEqual([]);
  });
});
