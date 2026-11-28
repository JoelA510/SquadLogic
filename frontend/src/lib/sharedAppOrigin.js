import { DESKTOP_REVISION, OFFICIAL_SITE_URL } from '../env.js';

/** Invitations and recovery emails must take the recipient to a reachable copy of this app. */
export function sharedAppOrigin() {
  return DESKTOP_REVISION ? new URL(OFFICIAL_SITE_URL).origin : window.location.origin;
}
