import { useId } from 'react';
import { DESKTOP_REVISION } from '../../env.js';

const repository = 'https://github.com/JoelA510/SquadLogic';

// Pin the separately published Windows asset after the checks in docs/windows.md.
// A web version bump alone does not produce an installer.
/** @type {{version: string, sha256: string} | null} */
const publishedInstaller = {
  version: '1.3.0',
  sha256: 'B929360D1315A02FCD629761928CBC6DFB381238F67EFE6CA3E253EEFB3AAE5C',
};

export default function WindowsDownload({ installer = publishedInstaller }) {
  const warningId = useId();
  const permissionId = useId();
  if (DESKTOP_REVISION) return null;

  const { version, sha256 } = installer ?? {};
  const available =
    typeof version === 'string' &&
    /^\d+\.\d+\.\d+$/.test(version) &&
    typeof sha256 === 'string' &&
    /^[a-f0-9]{64}$/i.test(sha256);

  return (
    <details className="mt-6 border-t border-border-subtle pt-4 text-sm text-text-secondary">
      <summary className="cursor-pointer font-semibold text-text-primary py-1">
        Work offline on Windows
      </summary>
      <div className="space-y-3 mt-3">
        <p>
          Keep your league on this PC with SquadLogic for Windows 11 (x64). No online account or
          server setup required.
        </p>
        <p>
          Choose <strong>Create local profile</strong> and set a password. Leave organization
          connections off to work locally. Protect any files you export separately.
        </p>
        <p id={permissionId}>
          <strong>Standard desktop permissions.</strong> SquadLogic can read and write files your
          Windows account can access. The app runs without administrator rights.
        </p>
        <a
          aria-describedby={permissionId}
          className="btn btn-primary"
          href="https://apps.microsoft.com/detail/9NVJVN0CZ8CP"
          rel="noreferrer"
        >
          Get it from Microsoft Store
        </a>
        <p>
          The free Store package is signed by Microsoft. It requires Microsoft Edge WebView2
          Runtime.
        </p>
        <div className="flex flex-wrap gap-3">
          <a
            className="text-link"
            href={`${repository}/blob/main/docs/windows-privacy.md`}
            rel="noreferrer"
          >
            Windows privacy policy
          </a>
          <a
            className="text-link"
            href={`${repository}/blob/main/docs/windows-offline-check.md`}
            rel="noreferrer"
          >
            Check offline operation
          </a>
        </div>
        {available ? (
          <>
            <p id={warningId} className="border-t border-border-subtle pt-3">
              <strong>The GitHub installer and app are unsigned.</strong> Windows may show an
              unknown publisher or block installation. Check the file before opening it.
            </p>
            <a
              aria-describedby={`${warningId} ${permissionId}`}
              className="btn btn-secondary"
              href={`${repository}/releases/download/v${version}/SquadLogic_${version}_x64-setup.exe`}
              rel="noreferrer"
            >
              Download from GitHub
            </a>
            <p className="break-all text-xs">
              Version {version} · SHA-256 <code>{sha256}</code>
            </p>
            <a
              className="text-link inline-block"
              href={`${repository}/releases/tag/v${version}`}
              rel="noreferrer"
            >
              How to verify the download
            </a>
          </>
        ) : (
          <p>
            The GitHub installer is not yet available.{' '}
            <a className="text-link" href={`${repository}/releases`} rel="noreferrer">
              Check releases
            </a>
          </p>
        )}
        <a
          className="text-link inline-block"
          href={`${repository}/blob/main/docs/windows.md`}
          rel="noreferrer"
        >
          Windows setup guide
        </a>
      </div>
    </details>
  );
}
