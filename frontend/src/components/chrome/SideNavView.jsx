import React, { useState } from 'react';
import PropTypes from 'prop-types';
import { NavLink, useLocation } from 'react-router-dom';
import { ChevronDown, ChevronLeft, ChevronRight } from 'lucide-react';

function NavItem({ item, collapsed = false, badge = null, onNavigate = undefined }) {
  const Icon = item.icon;
  return (
    <NavLink
      to={item.path}
      end={item.path === '/'}
      title={collapsed ? item.label : undefined}
      onClick={onNavigate}
      className={({ isActive }) => `nav-item ${isActive ? 'active' : ''}`}
    >
      <Icon size={17} className="ni-icon" aria-hidden="true" />
      <span className="ni-label">{item.label}</span>
      {badge != null && <span className={`ni-badge ${item.alert ? 'alert' : ''}`}>{badge}</span>}
    </NavLink>
  );
}

NavItem.propTypes = {
  item: PropTypes.object.isRequired,
  collapsed: PropTypes.bool,
  badge: PropTypes.node,
  onNavigate: PropTypes.func,
};

/**
 * The navigation drawer itself, with no knowledge of where its tree, badges or permissions come
 * from. The hosted workspace feeds it from `constants/navigation.js` and its hooks (`SideNav`);
 * the offline desktop workspace feeds it its own list.
 * Desktop: 256px ↔ 60px collapse. Mobile (900px and below): off-canvas drawer.
 *
 * @param {Object} props
 * @param {Array} props.nav - Items and groups, in the shape `constants/navigation.js` uses.
 * @param {(item: Object) => boolean} [props.visible] - Hides a grouped item when false.
 * @param {Object} [props.badges] - Counts keyed by an item's `badge`.
 * @param {boolean} [props.flat] - Show only the top-level items, under `flatLabel`.
 * @param {string} [props.flatLabel] - The heading over the flat list.
 * @param {React.ReactNode} [props.extra] - Rendered after the tree, inside the scroll area.
 * @param {boolean} [props.collapsed]
 * @param {() => void} [props.onToggleCollapsed]
 * @param {boolean} [props.mobileOpen]
 * @param {() => void} [props.onMobileClose]
 */
export default function SideNavView({
  nav,
  visible = () => true,
  badges = {},
  flat = false,
  flatLabel = 'Account',
  extra = null,
  collapsed = false,
  onToggleCollapsed,
  mobileOpen = false,
  onMobileClose = undefined,
}) {
  const location = useLocation();

  const [openGroups, setOpenGroups] = useState(() => {
    const init = {};
    nav.forEach((node) => {
      if (node.type === 'group') init[node.id] = true;
    });
    return init;
  });

  // Make sure the group containing the active route is open after a
  // navigation (render-phase state adjustment, not an effect).
  const activeGroup = nav.find(
    (node) => node.type === 'group' && node.items.some((item) => location.pathname === item.path)
  );
  const [lastPath, setLastPath] = useState(location.pathname);
  if (location.pathname !== lastPath) {
    setLastPath(location.pathname);
    if (activeGroup && !openGroups[activeGroup.id]) {
      setOpenGroups((open) => ({ ...open, [activeGroup.id]: true }));
    }
  }

  const handleNavigate = () => {
    if (mobileOpen) onMobileClose?.();
  };

  const flatItems = flat ? nav.filter((node) => node.type === 'item') : null;

  return (
    <>
      {mobileOpen && (
        <div
          className="fixed inset-0 bg-black/50 z-[65] nav-backdrop"
          onClick={onMobileClose}
          aria-hidden="true"
        />
      )}
      <aside
        id="primary-navigation-drawer"
        className={`nav ${collapsed ? 'collapsed' : ''}`}
        data-mobile-open={mobileOpen ? 'true' : undefined}
      >
        <nav className="nav-scroll" aria-label="Primary">
          {flatItems ? (
            <>
              {!collapsed && (
                <div className="nav-group-label" style={{ pointerEvents: 'none' }}>
                  {flatLabel}
                </div>
              )}
              {flatItems.map((item) => (
                <NavItem
                  key={item.id}
                  item={item}
                  collapsed={collapsed}
                  onNavigate={handleNavigate}
                />
              ))}
            </>
          ) : (
            nav.map((node) => {
              if (node.type === 'item') {
                return (
                  <NavItem
                    key={node.id}
                    item={node}
                    collapsed={collapsed}
                    onNavigate={handleNavigate}
                  />
                );
              }
              const items = node.items.filter(visible);
              if (items.length === 0) return null;
              const isOpen = openGroups[node.id];
              const hasActive = items.some((item) => location.pathname === item.path);
              return (
                <div className="nav-group" key={node.id}>
                  {collapsed ? (
                    <div
                      style={{ height: 1, background: 'var(--border-soft)', margin: '6px 8px' }}
                    />
                  ) : (
                    <button
                      type="button"
                      className={`nav-group-label ${isOpen ? '' : 'closed'}`}
                      aria-expanded={isOpen}
                      onClick={() =>
                        setOpenGroups((open) => ({ ...open, [node.id]: !open[node.id] }))
                      }
                    >
                      {node.label}
                      {hasActive && !isOpen && (
                        <span
                          style={{
                            width: 6,
                            height: 6,
                            borderRadius: 3,
                            background: 'var(--primary)',
                          }}
                        />
                      )}
                      <ChevronDown size={14} className="chev" aria-hidden="true" />
                    </button>
                  )}
                  {(isOpen || collapsed) && (
                    <div className="nav-children">
                      {items.map((item) => (
                        <NavItem
                          key={item.id}
                          item={item}
                          collapsed={collapsed}
                          badge={item.badge ? badges[item.badge] : null}
                          onNavigate={handleNavigate}
                        />
                      ))}
                    </div>
                  )}
                </div>
              );
            })
          )}
          {extra}
        </nav>
        <div className="nav-foot">
          <button
            type="button"
            className="nav-item"
            onClick={onToggleCollapsed}
            title={collapsed ? 'Expand navigation' : 'Collapse navigation'}
            style={{ margin: 0 }}
          >
            {collapsed ? (
              <ChevronRight size={18} className="ni-icon" aria-hidden="true" />
            ) : (
              <ChevronLeft size={18} className="ni-icon" aria-hidden="true" />
            )}
            <span className="ni-label">Collapse</span>
          </button>
        </div>
      </aside>
    </>
  );
}

SideNavView.propTypes = {
  nav: PropTypes.array.isRequired,
  visible: PropTypes.func,
  badges: PropTypes.object,
  flat: PropTypes.bool,
  flatLabel: PropTypes.string,
  extra: PropTypes.node,
  collapsed: PropTypes.bool,
  onToggleCollapsed: PropTypes.func,
  mobileOpen: PropTypes.bool,
  onMobileClose: PropTypes.func,
};
