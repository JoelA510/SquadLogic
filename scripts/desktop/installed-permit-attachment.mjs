import assert from 'node:assert/strict';
import { createHash, randomBytes } from 'node:crypto';
import { mkdtemp, readFile, rm, rmdir, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import path from 'node:path';
import { expect } from '@playwright/test';

const issuer = 'Pilot parks department';
const originalName = 'Pilot field permit.png';
const digest = (bytes) => createHash('sha256').update(bytes).digest('hex');

export async function attachPermit(page, appPid, selectFile) {
  const color = '#' + randomBytes(3).toString('hex');
  const image = await page.evaluate((color) => {
    const canvas = document.createElement('canvas');
    canvas.width = 32;
    canvas.height = 16;
    const context = canvas.getContext('2d');
    context.fillStyle = color;
    context.fillRect(0, 0, canvas.width, canvas.height);
    return canvas.toDataURL('image/png').split(',')[1];
  }, color);
  const bytes = Buffer.from(image, 'base64');
  const sha256 = digest(bytes);
  await page.getByRole('button', { name: 'Fields and availability', exact: true }).click();
  await page.getByRole('button', { name: 'Add permit', exact: true }).click();
  const editor = page.getByRole('dialog', { name: 'Add facility permit' });
  await editor.getByLabel('Issuing authority').fill(issuer);
  await editor.getByLabel('Valid from').fill('2026-01-01');
  await editor.getByLabel('Valid through').fill('2026-12-31');
  await editor.getByRole('checkbox', { name: 'East grass', exact: true }).check();
  await editor.getByRole('button', { name: 'Save permit' }).click();
  const permit = page
    .getByRole('listitem')
    .filter({ has: page.getByRole('heading', { name: issuer, exact: true }) });
  const directory = await mkdtemp(path.join(tmpdir(), 'squadlogic-permit-source-'));
  const original = path.join(directory, originalName);
  try {
    await writeFile(original, bytes, { flag: 'wx' });
    await selectFile(
      permit.getByRole('button', { name: 'Attach facility document' }),
      appPid,
      'OpenPermit',
      original
    );
    const review = page.getByRole('dialog', { name: 'Attach this facility document?' });
    await expect(review).toContainText(sha256);
    await review.getByRole('button', { name: 'Confirm attachment' }).click();
    await expect(permit.getByRole('button', { name: 'View image' })).toBeVisible();
  } finally {
    await rm(original, { force: true });
    await rmdir(directory);
  }
  return sha256;
}

export async function checkCopiedPermit(page, appPid, selectFile, sha256) {
  assert.match(sha256, /^[a-f0-9]{64}$/);
  await page.getByRole('button', { name: 'Fields and availability', exact: true }).click();
  const permit = page
    .getByRole('listitem')
    .filter({ has: page.getByRole('heading', { name: issuer, exact: true }) });
  await expect(permit).toContainText('East grass');
  await permit.getByRole('button', { name: 'View image' }).click();
  const preview = page.getByRole('dialog', { name: originalName });
  const image = preview.getByRole('img', { name: 'Facility permit from ' + issuer });
  await expect
    .poll(() => image.evaluate((element) => [element.naturalWidth, element.naturalHeight]))
    .toEqual([32, 16]);
  await preview.getByRole('button', { name: 'Close document' }).click();
  const directory = await mkdtemp(path.join(tmpdir(), 'squadlogic-permit-copy-'));
  const output = path.join(directory, 'Recovered permit.png');
  try {
    await selectFile(
      permit.getByRole('button', { name: 'Save a copy' }),
      appPid,
      'SavePermit',
      output,
      originalName
    );
    await expect(permit.getByRole('status')).toContainText(sha256);
    assert.equal(
      digest(await readFile(output)),
      sha256,
      'The copied league must recover the original permit bytes.'
    );
  } finally {
    await rm(output, { force: true });
    await rmdir(directory);
  }
}
