import React from 'react';
import PropTypes from 'prop-types';
import { FlaskConical } from 'lucide-react';
import { NAV } from '../../constants/navigation.js';
import { isAdminRole } from '../../constants/permissions.js';
import { usePermission } from '../../hooks/usePermission.js';
import { useNavBadges } from '../../hooks/useNavBadges.js';
import { useFeatures } from '../../hooks/useFeatures.js';
import { IS_MOCK_MODE } from '../../config.js';
import SideNavView from './SideNavView.jsx';

/**
 * Nested collapsible admin navigation, or Home alone for a role that is not an admin.
 * The drawer is `SideNavView`; this decides what the signed-in role may see in it.
 */
export default function SideNav({
  collapsed = false,
  onToggleCollapsed,
  mobileOpen = false,
  onMobileClose = undefined,
}) {
  const { can, role } = usePermission();
  const badges = useNavBadges();
  const { isEnabled } = useFeatures();

  // Admins (and a role not loaded yet) get the grouped admin nav, filtered by
  // permission. Any other role (a stale `coach`, `parent` or `player`: none can sign in)
  // gets Home and nothing else, not the admin shell.
  const isAdminNav = !role || isAdminRole(role);

  const visible = (item) =>
    (!item.permission || can(item.permission)) && (!item.feature || isEnabled(item.feature));

  return (
    <SideNavView
      nav={NAV}
      visible={visible}
      badges={badges}
      flat={!isAdminNav}
      collapsed={collapsed}
      onToggleCollapsed={onToggleCollapsed}
      mobileOpen={mobileOpen}
      onMobileClose={onMobileClose}
      extra={
        IS_MOCK_MODE && (
          <a
            href="https://github.com/JoelA510/SquadLogic/blob/main/docs/operations/ENVIRONMENT.md"
            target="_blank"
            rel="noopener noreferrer"
            className="nav-item"
            style={{ marginTop: 12, color: 'var(--warning-text)' }}
            title="Mock Mode Active"
          >
            <FlaskConical size={16} className="ni-icon" aria-hidden="true" />
            <span className="ni-label">Mock Mode Active</span>
          </a>
        )
      }
    />
  );
}

SideNav.propTypes = {
  collapsed: PropTypes.bool,
  onToggleCollapsed: PropTypes.func,
  mobileOpen: PropTypes.bool,
  onMobileClose: PropTypes.func,
};
