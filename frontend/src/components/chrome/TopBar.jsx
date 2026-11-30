import React from 'react';
import PropTypes from 'prop-types';
import { useNavigate } from 'react-router-dom';
import { Building2, Calendar, LogOut, Plus, Settings, Sparkles, User } from 'lucide-react';
import { useAuth } from '../../contexts/AuthContext.jsx';
import { useOrganization } from '../../contexts/OrganizationContext.jsx';
import { useTheme } from '../../contexts/ThemeContext.jsx';
import { usePermission } from '../../hooks/usePermission.js';
import Badge from '../ui/Badge.jsx';
import { initialsOf } from '../ui/Avatar.jsx';
import { isDemoOrganization } from '../../lib/demo.js';
import DemoTimer from '../auth/DemoTimer.jsx';
import DesktopBuildInfo from './DesktopBuildInfo.jsx';
import TopBarView from './TopBarView.jsx';

/**
 * Application top bar: brand, org/season switchers, global search,
 * Season Setup shortcut, theme toggle, notifications, account menu.
 * The bar is `TopBarView`; this fills it from the signed-in account and organization.
 */
export default function TopBar({ onToggleNav = undefined, mobileNavOpen = false }) {
  const navigate = useNavigate();
  const { user, signOut } = useAuth();
  const {
    organizations = [],
    currentOrganization,
    availableSeasons = [],
    currentSeasonSetting,
    switchOrganization,
    switchSeason,
  } = useOrganization();
  const { themeMode, toggleThemeMode } = useTheme();
  const { can, PERMISSIONS } = usePermission();
  const displayName =
    user?.profile?.full_name ||
    [user?.profile?.first_name, user?.profile?.last_name].filter(Boolean).join(' ') ||
    user?.email ||
    'Account';
  const displayEmail = user?.email || user?.profile?.email || '';
  const initials = initialsOf(displayName) || '?';

  // A demo visitor is anonymous and the server refuses them a tenant of their own (D3), so the
  // demo's switcher offers no way to create one.
  const inDemo = isDemoOrganization(currentOrganization);
  const orgItems = [
    ...organizations.map((member) => ({
      id: member.organization_id,
      label: member.organizations?.name || member.organization_id,
      icon: Building2,
      checked: currentOrganization?.id === member.organizations?.id,
      onSelect: () => switchOrganization(member.organization_id),
    })),
    ...(inDemo
      ? []
      : [
          {
            id: 'new-org',
            label: 'New organization…',
            icon: Plus,
            separatorAbove: true,
            onSelect: () => navigate('/organizations/new'),
          },
        ]),
  ];

  // The organization's one active season is first and carries no tag; any other shows its status
  // (a draft is listed for admins and staff only: the context withholds it from everyone else).
  const seasonItems = availableSeasons.map((season) => ({
    id: String(season.id),
    label:
      (season.name || String(season.id)) +
      (season.status && season.status !== 'active' ? ` (${season.status})` : ''),
    icon: Calendar,
    checked: currentSeasonSetting?.id === season.id,
    onSelect: () => switchSeason(season),
  }));

  const accountItems = [
    {
      id: 'account',
      label: 'Account settings',
      icon: User,
      onSelect: () => navigate('/account'),
    },
    ...(can(PERMISSIONS.MANAGE_ORGANIZATION)
      ? [
          {
            id: 'org-settings',
            label: 'Organization settings',
            icon: Settings,
            onSelect: () => navigate('/settings'),
          },
        ]
      : []),
    {
      id: 'sign-out',
      label: 'Sign out',
      icon: LogOut,
      danger: true,
      separatorAbove: true,
      onSelect: () => signOut(),
    },
  ];

  return (
    <TopBarView
      onToggleNav={onToggleNav}
      mobileNavOpen={mobileNavOpen}
      onHome={() => navigate('/')}
      brandNote={<DesktopBuildInfo />}
      switchers={[
        {
          label: 'Organization',
          icon: Building2,
          value: currentOrganization?.name || 'Select organization',
          items: orgItems,
        },
        ...(seasonItems.length > 0
          ? [
              {
                label: 'Season',
                icon: Calendar,
                value: currentSeasonSetting?.name || 'No seasons',
                items: seasonItems,
              },
            ]
          : []),
      ]}
      searchPlaceholder="Search players, teams, coaches, games…"
      actions={
        <>
          <DemoTimer />
          {can(PERMISSIONS.MANAGE_GLOBAL_SETTINGS) && (
            <button type="button" className="btn btn-default sm" onClick={() => navigate('/setup')}>
              <Sparkles size={14} aria-hidden="true" />
              Season Setup
            </button>
          )}
        </>
      }
      themeMode={themeMode}
      onToggleTheme={toggleThemeMode}
      notifications
      account={{
        name: displayName,
        initials,
        items: accountItems,
        header: (
          <span style={{ textTransform: 'none', letterSpacing: 0 }}>
            <span style={{ display: 'block', fontWeight: 700, fontSize: 13 }}>{displayName}</span>
            {displayEmail && (
              <span className="muted" style={{ display: 'block', fontSize: 12, fontWeight: 500 }}>
                {displayEmail}
              </span>
            )}
            <span style={{ display: 'inline-block', marginTop: 6 }}>
              <Badge tone="info" dot>
                {user?.profile?.role || 'member'}
              </Badge>
            </span>
          </span>
        ),
      }}
    />
  );
}

TopBar.propTypes = {
  onToggleNav: PropTypes.func,
  mobileNavOpen: PropTypes.bool,
};
