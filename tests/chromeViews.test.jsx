import React from 'react';
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { MemoryRouter } from 'react-router-dom';
import { fireEvent, render, screen, within } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { Calendar, Home, Users } from 'lucide-react';
import SideNavView from '../frontend/src/components/chrome/SideNavView.jsx';
import TopBarView from '../frontend/src/components/chrome/TopBarView.jsx';

// The views are what the offline desktop workspace renders. Nothing here mocks a hosted context,
// hook or client: a view that reached for one would throw.

const NAV = [
  { type: 'item', id: 'home', label: 'Start', icon: Home, path: '/' },
  {
    type: 'group',
    id: 'people',
    label: 'People',
    items: [
      { id: 'teams', label: 'Teams', icon: Users, path: '/teams', badge: 'teams' },
      { id: 'hidden', label: 'Hidden', icon: Users, path: '/hidden' },
    ],
  },
];

describe('SideNavView', () => {
  it('renders the tree it is given and marks the current route', () => {
    render(
      <MemoryRouter initialEntries={['/teams']}>
        <SideNavView
          nav={NAV}
          visible={(item) => item.id !== 'hidden'}
          badges={{ teams: 4 }}
          onToggleCollapsed={vi.fn()}
        />
      </MemoryRouter>
    );
    const nav = screen.getByRole('navigation', { name: 'Primary' });
    expect(within(nav).getByRole('link', { name: 'Start' })).not.toHaveAttribute('aria-current');
    const teams = within(nav).getByRole('link', { name: /Teams/ });
    expect(teams).toHaveAttribute('aria-current', 'page');
    expect(teams).toHaveTextContent('4');
    expect(within(nav).queryByRole('link', { name: 'Hidden' })).toBeNull();
  });

  it('closes and reopens a group', () => {
    render(
      <MemoryRouter>
        <SideNavView nav={NAV} onToggleCollapsed={vi.fn()} />
      </MemoryRouter>
    );
    const group = screen.getByRole('button', { name: 'People' });
    expect(group).toHaveAttribute('aria-expanded', 'true');
    fireEvent.click(group);
    expect(group).toHaveAttribute('aria-expanded', 'false');
    expect(screen.queryByRole('link', { name: 'Teams' })).toBeNull();
  });

  it('shows only the top-level items when flat, and its extra content', () => {
    render(
      <MemoryRouter>
        <SideNavView
          nav={NAV}
          flat
          flatLabel="Profile"
          extra={<a href="https://example.invalid/">Elsewhere</a>}
          onToggleCollapsed={vi.fn()}
        />
      </MemoryRouter>
    );
    expect(screen.getByText('Profile')).toBeVisible();
    expect(screen.getByRole('link', { name: 'Start' })).toBeVisible();
    expect(screen.queryByRole('link', { name: 'Teams' })).toBeNull();
    expect(screen.getByRole('link', { name: 'Elsewhere' })).toBeVisible();
  });
});

describe('TopBarView', () => {
  const account = (items) => ({
    name: 'Local Admin',
    initials: 'LA',
    header: 'Local Admin',
    items,
  });

  it('offers the switchers, theme toggle and account menu it is given', () => {
    const choose = vi.fn();
    const lock = vi.fn();
    const toggleTheme = vi.fn();
    const home = vi.fn();
    render(
      <TopBarView
        navToggle={false}
        onHome={home}
        switchers={[
          {
            label: 'League',
            icon: Calendar,
            value: 'Sample League',
            items: [{ id: 'all', label: 'All local leagues', onSelect: choose }],
          },
        ]}
        themeMode="light"
        onToggleTheme={toggleTheme}
        account={account([{ id: 'lock', label: 'Lock profile', onSelect: lock }])}
      />
    );
    expect(screen.queryByRole('button', { name: 'Hamburger Menu' })).toBeNull();
    expect(screen.queryByRole('textbox', { name: 'Global search' })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Notifications' })).toBeNull();

    fireEvent.click(screen.getByRole('button', { name: 'SquadLogic home' }));
    expect(home).toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'Active League: Sample League' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'All local leagues' }));
    expect(choose).toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'Switch to dark mode' }));
    expect(toggleTheme).toHaveBeenCalled();

    fireEvent.click(screen.getByRole('button', { name: 'Account menu for Local Admin, LA' }));
    fireEvent.click(screen.getByRole('menuitem', { name: 'Lock profile' }));
    expect(lock).toHaveBeenCalled();
  });

  it('focuses the search on "/" only when it has a search', () => {
    render(
      <TopBarView
        onHome={vi.fn()}
        searchPlaceholder="Search…"
        themeMode="dark"
        onToggleTheme={vi.fn()}
        account={account([])}
      />
    );
    expect(screen.getByRole('button', { name: 'Switch to light mode' })).toBeVisible();
    fireEvent.keyDown(document, { key: '/' });
    expect(screen.getByRole('textbox', { name: 'Global search' })).toHaveFocus();
  });
});

describe('the views stay free of the hosted workspace', () => {
  it.each(['SideNavView.jsx', 'TopBarView.jsx'])(
    '%s imports no context, hook or client',
    (file) => {
      const source = readFileSync(
        path.join(process.cwd(), 'frontend/src/components/chrome', file),
        'utf8'
      );
      const imports = [...source.matchAll(/from '([^']+)'/g)].map((match) => match[1]);
      expect(imports.length).toBeGreaterThan(0);
      for (const path of imports) {
        expect(path).not.toMatch(/contexts\/|hooks\/|\/lib\/|config\.js|env\.js|constants\//);
      }
    }
  );
});
