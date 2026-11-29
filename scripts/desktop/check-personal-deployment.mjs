import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  isDesktopDescriptorContentType,
  parseDesktopCapabilities,
  parseDesktopDeploymentDescriptor,
  validateDeployment,
} from '../../packages/core/src/desktop/deployment.js';

// The public check does not authenticate a member or send a league record.
export async function checkPersonalDeployment(input, options = {}) {
  const { apiOrigin, authOrigin, publicKey } = validateDeployment(input, options);
  const response = await fetch(new URL('/rest/v1/rpc/desktop_sync_capabilities', apiOrigin), {
    method: 'POST',
    headers: { apikey: publicKey, 'Content-Type': 'application/json', Accept: 'application/json' },
    body: '{}',
    redirect: 'manual',
    signal: AbortSignal.timeout(15_000),
  });
  if (response.status >= 300 && response.status < 400) {
    throw new Error('The API redirected the connection check. Enter the final project API origin.');
  }
  if (response.status === 401 || response.status === 403) {
    throw new Error(
      'Check the project’s publishable key and the capability function’s anon permission.'
    );
  }
  if (!response.ok) {
    throw new Error(
      `The connection check returned HTTP ${response.status}. Check the project origin, desktop migrations and Data API schema cache.`
    );
  }
  let capabilities;
  try {
    capabilities = await response.json();
  } catch (error) {
    if (!(error instanceof SyntaxError)) throw error;
    throw new Error(
      'The project returned an unreadable capability response. Check the API origin.'
    );
  }
  const parsed = parseDesktopCapabilities(capabilities);
  const descriptor = await fetch(new URL('/.well-known/squadlogic-desktop.json', authOrigin), {
    redirect: 'manual',
    signal: AbortSignal.timeout(15_000),
    headers: { Accept: 'application/json' },
  });
  if (!descriptor.ok) {
    throw new Error(
      'Publish the desktop descriptor on the exact authentication website, without redirects.'
    );
  }
  if (!isDesktopDescriptorContentType(descriptor.headers.get('content-type'))) {
    throw new Error(
      'Serve the desktop descriptor with Content-Type application/json, then rerun the check.'
    );
  }
  let document;
  try {
    document = await descriptor.json();
  } catch (error) {
    if (!(error instanceof SyntaxError)) throw error;
    throw new Error('The authentication website returned an unreadable desktop descriptor.');
  }
  parseDesktopDeploymentDescriptor(document, apiOrigin, {
    ...options,
    expectedPublicKey: publicKey,
  });
  return parsed;
}

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  try {
    const result = await checkPersonalDeployment({
      apiOrigin: process.env.SQUADLOGIC_PROJECT_URL,
      authOrigin: process.env.SQUADLOGIC_AUTH_ORIGIN,
      publicKey: process.env.SQUADLOGIC_PROJECT_PUBLIC_KEY,
    });
    console.log(
      `SquadLogic desktop protocol ${result.protocolVersion}, snapshot envelope ${result.snapshotSchemaVersion}, typed archive schema ${result.archiveSchemaVersion}. All required sync capabilities are advertised.`
    );
  } catch (error) {
    // Do not print request headers, raw response bodies or nested transport causes.
    console.error(error.message);
    process.exitCode = 1;
  }
}
