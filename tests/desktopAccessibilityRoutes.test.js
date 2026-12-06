// @vitest-environment node
import { readFileSync } from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { DESKTOP_SECTIONS } from '../frontend/src/constants/desktopNavigation.js';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const routing = readFileSync(
  path.join(root, 'frontend/src/components/desktop/DesktopLeagueSeason.jsx'),
  'utf8'
);

function declaredRoutes(source) {
  // Treat a new Route shape as a failing census until its path can be checked.
  return [...source.matchAll(/<Route\b([^>]+?)(?:\s+element=|\/?>)/gs)]
    .map(([, attributes]) => {
      const path = attributes.match(/\bpath="([^"]+)"/);
      if (!path) throw new Error('Unrecognized desktop Route path: ' + attributes.trim());
      return path[1];
    })
    .filter((path) => path !== '*')
    .sort();
}

describe('desktop installed accessibility coverage', () => {
  it('checks each static desktop route offered by the installed build', () => {
    const declared = declaredRoutes(routing);
    expect(declared).toContain('/home');
    expect(declared).toContain('/history');
    const scanned = DESKTOP_SECTIONS.map((section) => section.path).sort();
    expect(scanned).toEqual(declared);
  });
  it('detects a route added to the router without an installed accessibility scan', () => {
    const changed = declaredRoutes(
      routing + '\n<Route path="/synthetic-missing" element={<Example />} />'
    );
    const scanned = DESKTOP_SECTIONS.map((section) => section.path);
    expect(changed.filter((path) => !scanned.includes(path))).toEqual(['/synthetic-missing']);
    expect(() => declaredRoutes('<Route path={computed} element={<Example />} />')).toThrow(
      'Unrecognized'
    );
  });
});
