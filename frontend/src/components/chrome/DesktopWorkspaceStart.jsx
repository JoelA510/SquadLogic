import logo from '../../assets/SL-Logo.png';
import { sharedAppOrigin } from '../../lib/sharedAppOrigin.js';
import DesktopBuildInfo from './DesktopBuildInfo.jsx';

export default function DesktopWorkspaceStart() {
  const workspace = `${sharedAppOrigin()}/`;
  return (
    <main className="demo-page">
      <section
        className="section-panel glass-panel-premium demo-page-card"
        aria-labelledby="desktop-start-title"
      >
        <img src={logo} alt="" width="96" height="96" />
        <h1 id="desktop-start-title">SquadLogic Desktop</h1>
        <p>Your league workspace requires an internet connection.</p>
        <a className="btn btn-primary" href={workspace}>
          Open league workspace
        </a>
        <a className="text-link" href={workspace} target="_blank" rel="noopener noreferrer">
          Open SquadLogic in your browser
        </a>
        <DesktopBuildInfo />
      </section>
    </main>
  );
}
