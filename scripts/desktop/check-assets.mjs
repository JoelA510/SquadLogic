import { existsSync, readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export function checkDesktopAssets(directory) {
  const index = readFileSync(path.join(directory, 'index.html'), 'utf8');
  const assets = Array.from(index.matchAll(/(?:src|href)="(\/assets\/[^"]+)"/g), ([, url]) => url);
  if (!assets.some((url) => url.endsWith('.js'))) throw new Error('Missing desktop entry script');
  for (const asset of assets) {
    const file = path.resolve(directory, '.' + asset);
    if (!file.startsWith(path.resolve(directory, 'assets') + path.sep) || !existsSync(file)) {
      throw new Error('Missing bundled frontend asset: ' + asset);
    }
  }
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  if (!/^[0-9a-f]{8}$/.test(process.env.SQUADLOGIC_DESKTOP_REVISION ?? '')) {
    throw new Error('Start the desktop build with npm run desktop:build');
  }
  checkDesktopAssets(fileURLToPath(new URL('../../dist/', import.meta.url)));
}
