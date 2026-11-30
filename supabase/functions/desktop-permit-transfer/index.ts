/**
 * Edge Function: desktop-permit-transfer
 *
 * The facility documents of an organization, for the desktop: it prepares the
 * digests of the documents its permits have attached now, serves the bytes of
 * one a reviewed download names, takes in the current document a reviewed
 * upload sends, and removes the documents nothing points at any more.
 *
 * Served through `withFailureLogging`, like every other function here, so an
 * unhandled failure is attributable. The telemetry records the organization
 * and nothing about the document: no name, path or digest.
 *
 * Every read and write of league data uses the caller's own session. The
 * deployment's own key is used for exactly one statement — recording what the
 * deployment itself read back from a staged object — so that digest carries
 * the deployment's provenance. It is never sent to a client.
 */
import { serve } from 'https://deno.land/std@0.223.0/http/server.ts';
import { withFailureLogging } from '../_shared/logtail.ts';
import { handlePermitTransfer } from '../_shared/desktopPermitTransfer.ts';

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

const handler = withFailureLogging('desktop-permit-transfer', async (request, logCtx) => {
  const api = Deno.env.get('SUPABASE_URL');
  const key = Deno.env.get('SUPABASE_ANON_KEY');
  const recorder = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
  if (!api || !key) {
    return Response.json(
      { error: 'The facility document service needs deployment configuration.' },
      { status: 503 }
    );
  }
  // Recorded once it is an organization this request can name at all; the
  // handler is what decides whether this administrator may act on it.
  const organization = new URL(request.url).searchParams.get('organizationId') ?? '';
  if (uuid.test(organization)) {
    logCtx.organizationId = organization;
  }
  return await handlePermitTransfer(request, { api, key, recorder });
});

serve(handler);
