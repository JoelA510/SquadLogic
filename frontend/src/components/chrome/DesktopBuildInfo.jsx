import { APP_VERSION, DESKTOP_REVISION } from '../../env.js';

export default function DesktopBuildInfo() {
  if (!DESKTOP_REVISION) return null;
  return (
    <small className="text-xs text-text-secondary">
      Desktop {APP_VERSION} ({DESKTOP_REVISION})
    </small>
  );
}
