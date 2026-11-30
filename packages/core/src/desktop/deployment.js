const archiveSchemaVersion = 16;
const requiredCapabilities = ['organization_snapshot', 'reviewed_apply', 'version_restore'];

export function isDesktopDescriptorContentType(contentType) {
  return (
    typeof contentType === 'string' &&
    contentType.split(';', 1)[0].trim().toLowerCase() === 'application/json'
  );
}

function origin(value, allowLocalTest) {
  if (typeof value !== 'string' || !URL.canParse(value)) {
    throw new Error('Enter a complete HTTPS origin.');
  }
  const url = new URL(value);
  const local = allowLocalTest && ['127.0.0.1', '[::1]'].includes(url.hostname);
  if (
    (url.protocol !== 'https:' && !(local && url.protocol === 'http:')) ||
    !/^https?:\/\/[^\s/?#@\\]+\/?$/i.test(value)
  ) {
    throw new Error('Enter the HTTPS origin only, without a path, query, fragment or credentials.');
  }
  return url.origin;
}

function publicClientKey(value) {
  if (typeof value !== 'string' || value.length > 4096) return false;
  if (/^sb_publishable_[A-Za-z0-9_-]+$/.test(value)) return true;
  const parts = /^([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)\.([A-Za-z0-9_-]+)$/.exec(value);
  if (!parts) return false;
  try {
    // This checks the kind of public key the operator provided. The destination
    // itself authenticates the key on the following request.
    return JSON.parse(atob(parts[2].replace(/-/g, '+').replace(/_/g, '/')))?.role === 'anon';
  } catch (error) {
    if (error instanceof SyntaxError || error.name === 'InvalidCharacterError') return false;
    throw error;
  }
}

/** Validate the public descriptor before credentials can leave this device. */
export function validateDeployment(deployment, { allowLocalTest = false } = {}) {
  const apiOrigin = origin(deployment?.apiOrigin, allowLocalTest);
  const authOrigin = origin(deployment?.authOrigin, allowLocalTest);
  if (!publicClientKey(deployment.publicKey)) {
    throw new Error('Use this project’s publishable key or its legacy anon key.');
  }
  return { apiOrigin, authOrigin, publicKey: deployment.publicKey };
}

/** Public-client discovery for the operator's exact consent site and API origin. */
export function parseDesktopDeploymentDescriptor(
  value,
  expectedApiOrigin,
  { allowLocalTest = false, expectedPublicKey = undefined } = {}
) {
  if (
    value?.product !== 'SquadLogic' ||
    !['apiOrigin,clientId,product', 'apiOrigin,clientId,product,publicKey'].includes(
      Object.keys(value).sort().join(',')
    ) ||
    typeof value.clientId !== 'string' ||
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(value.clientId)
  ) {
    throw new Error(
      'Publish the SquadLogic desktop descriptor with its API origin and public OAuth client ID.'
    );
  }
  const apiOrigin = origin(value.apiOrigin, allowLocalTest);
  if (apiOrigin !== origin(expectedApiOrigin, allowLocalTest)) {
    throw new Error('The consent site is configured for a different Supabase project.');
  }
  if (
    Object.hasOwn(value, 'publicKey') &&
    (!publicClientKey(value.publicKey) ||
      (expectedPublicKey !== undefined && expectedPublicKey !== value.publicKey))
  ) {
    throw new Error(
      'The consent website must list the same publishable project key as the selected deployment.'
    );
  }
  return {
    product: 'SquadLogic',
    apiOrigin,
    clientId: value.clientId,
    ...(value.publicKey ? { publicKey: value.publicKey } : {}),
  };
}

/** Validate the public protocol before authorizing authentication or a transfer. */
export function parseDesktopCapabilities(value) {
  if (
    value?.product !== 'SquadLogic' ||
    value.protocolVersion !== 1 ||
    value.snapshotSchemaVersion !== 1 ||
    value.archiveSchemaVersion !== archiveSchemaVersion
  ) {
    throw new Error(
      `Install a SquadLogic deployment compatible with desktop protocol 1, snapshot envelope 1 and typed archive schema ${archiveSchemaVersion}.`
    );
  }
  if (
    !Array.isArray(value.capabilities) ||
    !value.capabilities.every((item) => typeof item === 'string')
  ) {
    throw new Error('The deployment returned an invalid capability list. Check its migrations.');
  }
  const missing = requiredCapabilities.filter((item) => !value.capabilities.includes(item));
  if (missing.length) {
    throw new Error(`Update the deployment. Missing desktop capabilities: ${missing.join(', ')}.`);
  }
  return {
    product: value.product,
    protocolVersion: value.protocolVersion,
    snapshotSchemaVersion: value.snapshotSchemaVersion,
    archiveSchemaVersion: value.archiveSchemaVersion,
    capabilities: [...value.capabilities],
  };
}
