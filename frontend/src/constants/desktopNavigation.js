import {
  House,
  Shield,
  UserRoundCheck,
  Calendar,
  Flag,
  Map,
  Download,
  Upload,
  FileText,
  RefreshCw,
  KeyRound,
  History,
  Settings,
} from 'lucide-react';

/** @typedef {{ id: string, label: string, path: string, icon: import('lucide-react').LucideIcon, needs?: string }} DesktopSection */
/** @typedef {{ type: 'group', id: string, label: string, items: DesktopSection[] } | (DesktopSection & {type: 'item'})} DesktopNavNode */

/**
 * The offline desktop workspace's navigation tree, in the shape `SideNavView` renders.
 *
 * `needs` names the client or handler a section cannot work without. A build or profile that
 * lacks it does not offer the section.
 * @type {DesktopNavNode[]}
 */
export const DESKTOP_NAV = [
  { type: 'item', id: 'home', label: 'Home', icon: House, path: '/home' },
  {
    type: 'group',
    id: 'people',
    label: 'People',
    items: [
      { id: 'teams', label: 'Teams', icon: Shield, path: '/teams' },
      {
        id: 'coaches',
        label: 'Coaches and evaluations',
        icon: UserRoundCheck,
        path: '/coaches',
        needs: 'peopleClient',
      },
    ],
  },
  {
    type: 'group',
    id: 'scheduling',
    label: 'Scheduling',
    items: [
      { id: 'practices', label: 'Practices', icon: Calendar, path: '/practices' },
      { id: 'games', label: 'Games', icon: Flag, path: '/games' },
      { id: 'fields', label: 'Fields and availability', icon: Map, path: '/fields' },
    ],
  },
  {
    type: 'group',
    id: 'data',
    label: 'Data',
    items: [
      { id: 'import', label: 'Import', icon: Upload, path: '/import' },
      {
        id: 'reports',
        label: 'Reports and exports',
        icon: Download,
        path: '/reports',
        needs: 'reportClient',
      },
      {
        id: 'league-file',
        label: 'League file',
        icon: FileText,
        path: '/league-file',
        needs: 'archive',
      },
    ],
  },
  {
    type: 'group',
    id: 'administration',
    label: 'Administration',
    items: [
      { id: 'sync', label: 'Organization sync', icon: RefreshCw, path: '/sync', needs: 'onSync' },
      {
        id: 'access',
        label: 'Local league access',
        icon: KeyRound,
        path: '/access',
        needs: 'sharingClient',
      },
      {
        id: 'history',
        label: 'Operation history',
        icon: History,
        path: '/history',
        needs: 'terminalClient',
      },
      { id: 'settings', label: 'Season settings', icon: Settings, path: '/settings' },
    ],
  },
];

/** Where a league opens. */
export const DESKTOP_START_PATH = '/home';

/** Every routed section, flattened: `{ id, label, path, needs }`. */
export const DESKTOP_SECTIONS = DESKTOP_NAV.flatMap((node) =>
  node.type === 'group' ? node.items : [node]
);
