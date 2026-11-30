import React, { useEffect, useRef } from 'react';
import PropTypes from 'prop-types';
import { Bell, ChevronDown, Menu, Moon, Search, Sun } from 'lucide-react';
import Dropdown from '../ui/Dropdown.jsx';
import logo from '../../assets/SL-Logo.png';

function CtxSwitcher({ label, icon: Icon, value, items }) {
  return (
    <Dropdown
      alignRight={false}
      header={label}
      items={items}
      renderTrigger={({ toggle, open, triggerProps }) => (
        <button
          type="button"
          className="ctx-switch"
          onClick={toggle}
          aria-label={`Active ${label}: ${value}`}
          {...triggerProps}
        >
          <Icon size={16} className="muted" aria-hidden="true" />
          <span
            style={{
              display: 'flex',
              flexDirection: 'column',
              alignItems: 'flex-start',
              lineHeight: 1.15,
              minWidth: 0,
            }}
          >
            {/* The space keeps "<label> <value>" a phrase of the aria-label (WCAG 2.5.3). */}
            <span className="ctx-label">{label}</span> <span className="ctx-val">{value}</span>
          </span>
          <ChevronDown
            size={15}
            className="muted"
            aria-hidden="true"
            style={{ transform: open ? 'rotate(180deg)' : undefined, transition: 'transform .12s' }}
          />
        </button>
      )}
    />
  );
}

CtxSwitcher.propTypes = {
  label: PropTypes.string.isRequired,
  icon: PropTypes.elementType.isRequired,
  value: PropTypes.string.isRequired,
  items: PropTypes.array.isRequired,
};

/**
 * The top bar itself: brand, context switchers, optional global search, a slot for actions, the
 * theme toggle, optional notifications and the account menu. It knows nothing about who is
 * signed in or where the switchers' values come from. The hosted workspace feeds it from its
 * contexts (`TopBar`); the offline desktop workspace feeds it the local profile and league.
 *
 * @param {Object} props
 * @param {boolean} [props.navToggle] - Show the hamburger that opens the drawer.
 * @param {() => void} [props.onToggleNav]
 * @param {boolean} [props.mobileNavOpen]
 * @param {() => void} props.onHome - The brand's action.
 * @param {React.ReactNode} [props.brandNote] - Shown under the brand.
 * @param {Array<{label: string, icon: React.ElementType, value: string, items: Array}>} [props.switchers]
 * @param {string} [props.searchPlaceholder] - Shows the global search when given.
 * @param {React.ReactNode} [props.actions] - Between the spacer and the theme toggle.
 * @param {'light'|'dark'} props.themeMode
 * @param {() => void} props.onToggleTheme
 * @param {boolean} [props.notifications]
 * @param {{name: string, initials: string, header: React.ReactNode, items: Array}} props.account
 */
export default function TopBarView({
  navToggle = true,
  onToggleNav = undefined,
  mobileNavOpen = false,
  onHome,
  brandNote = null,
  switchers = [],
  searchPlaceholder = undefined,
  actions = null,
  themeMode,
  onToggleTheme,
  notifications = false,
  account,
}) {
  const searchRef = useRef(null);

  // "/" focuses the global search unless the user is already typing somewhere.
  useEffect(() => {
    if (!searchPlaceholder) return undefined;
    const handler = (event) => {
      if (event.key !== '/' || event.metaKey || event.ctrlKey || event.altKey) return;
      const tag = document.activeElement?.tagName;
      if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return;
      if (document.activeElement instanceof HTMLElement && document.activeElement.isContentEditable)
        return;
      event.preventDefault();
      searchRef.current?.focus();
    };
    document.addEventListener('keydown', handler);
    return () => document.removeEventListener('keydown', handler);
  }, [searchPlaceholder]);

  return (
    <header className="topbar">
      {navToggle && (
        <button
          type="button"
          className="icon-btn nav-toggle"
          onClick={onToggleNav}
          aria-label="Hamburger Menu"
          aria-expanded={mobileNavOpen}
          aria-controls="primary-navigation-drawer"
        >
          <Menu size={20} />
        </button>
      )}
      <div className="flex shrink-0 flex-col items-start">
        <button
          type="button"
          className="brand"
          onClick={onHome}
          style={{ cursor: 'pointer', background: 'none', border: 'none', padding: 0 }}
          aria-label="SquadLogic home"
        >
          <span className="brand-mark">
            <img src={logo} alt="" />
          </span>
          <span className="brand-name">
            Squad<b>Logic</b>
          </span>
        </button>
        {brandNote}
      </div>

      {switchers.map((switcher) => (
        <CtxSwitcher key={switcher.label} {...switcher} />
      ))}

      {searchPlaceholder && (
        <div className="global-search">
          <Search size={16} className="gs-icon" aria-hidden="true" />
          <input ref={searchRef} placeholder={searchPlaceholder} aria-label="Global search" />
          <kbd>/</kbd>
        </div>
      )}

      <div className="topbar-spacer" />

      {actions}

      <button
        type="button"
        className="icon-btn"
        onClick={onToggleTheme}
        aria-label={themeMode === 'dark' ? 'Switch to light mode' : 'Switch to dark mode'}
        title={themeMode === 'dark' ? 'Light mode' : 'Dark mode'}
      >
        {themeMode === 'dark' ? <Sun size={18} /> : <Moon size={18} />}
      </button>
      {notifications && (
        <button type="button" className="icon-btn" aria-label="Notifications" title="Notifications">
          <Bell size={18} />
        </button>
      )}

      <Dropdown
        header={account.header}
        items={account.items}
        renderTrigger={({ toggle, triggerProps }) => (
          <button
            type="button"
            className="avatar"
            onClick={toggle}
            aria-label={`Account menu for ${account.name}, ${account.initials}`}
            style={{ marginLeft: 2, border: 'none', cursor: 'pointer' }}
            {...triggerProps}
          >
            {account.initials}
          </button>
        )}
      />
    </header>
  );
}

TopBarView.propTypes = {
  navToggle: PropTypes.bool,
  onToggleNav: PropTypes.func,
  mobileNavOpen: PropTypes.bool,
  onHome: PropTypes.func.isRequired,
  brandNote: PropTypes.node,
  switchers: PropTypes.array,
  searchPlaceholder: PropTypes.string,
  actions: PropTypes.node,
  themeMode: PropTypes.string.isRequired,
  onToggleTheme: PropTypes.func.isRequired,
  notifications: PropTypes.bool,
  account: PropTypes.shape({
    name: PropTypes.string.isRequired,
    initials: PropTypes.string.isRequired,
    header: PropTypes.node,
    items: PropTypes.array.isRequired,
  }).isRequired,
};
