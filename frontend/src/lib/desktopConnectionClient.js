import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const id = z.uuid(),
  text = z.string().min(1);
const organization = z.object({ organizationId: id, name: text, role: text });
const connection = z.object({
  connectionId: id,
  apiOrigin: z.url(),
  authOrigin: z.url(),
  organizationId: id,
  organizationName: text,
  role: text,
  remembered: z.boolean(),
  connected: z.boolean(),
  // Whether this profile can sign in again without the deployment's website: a remembered
  // token, or a refresh grant the unlocked profile still holds in memory. The native shell and
  // these assets ship in one installer, so the field is required rather than defaulted.
  renewable: z.boolean(),
});
const poll = z.discriminatedUnion('status', [
  z.object({ status: z.literal('waiting') }),
  z.object({ status: z.literal('denied') }),
  z.object({ status: z.literal('expired') }),
  z.object({ status: z.literal('restartRequired'), message: z.string().min(1).max(500) }),
  z.object({ status: z.literal('chooseOrganization'), organizations: z.array(organization) }),
]);
const waiting = z.object({ status: z.literal('waiting'), attemptId: id });
const selected = z.object({ connection });

export function createDesktopConnectionClient(session, invoke = invokeDesktop) {
  async function call(request, schema) {
    const raw = await invoke('local_deployment_connection', { session, request });
    const parsed = schema.safeParse(raw);
    if (!parsed.success)
      throw new Error(
        'SquadLogic could not verify the organization connection result. Reopen connections to check the saved state.'
      );
    return parsed.data;
  }
  return {
    openWorkspace: (connectionId) =>
      call(
        { type: 'openWorkspace', connectionId: id.parse(connectionId) },
        z.object({ status: z.literal('opened') })
      ),
    openAccessManagement: (connectionId) =>
      call(
        { type: 'openAccessManagement', connectionId: id.parse(connectionId) },
        z.object({ status: z.literal('opened') })
      ),
    list: () => call({ type: 'list' }, z.object({ connections: z.array(connection) })),
    beginOfficial: () => call({ type: 'beginOfficial' }, waiting),
    begin: (deployment) => call({ type: 'begin', deployment }, waiting),
    poll: (attemptId) => call({ type: 'poll', attemptId: id.parse(attemptId) }, poll),
    cancel: (attemptId) =>
      call(
        { type: 'cancel', attemptId: id.parse(attemptId) },
        z.object({ status: z.literal('canceled') })
      ),
    select: (attemptId, organizationId, remember) =>
      call(
        {
          type: 'selectOrganization',
          attemptId: id.parse(attemptId),
          organizationId: id.parse(organizationId),
          remember: z.boolean().parse(remember),
        },
        selected
      ),
    manage: async (type, connectionId) => {
      z.enum(['resume', 'disconnect', 'forget', 'revoke']).parse(type);
      const request = { type, connectionId: id.parse(connectionId) };
      if (type === 'resume') {
        const result = await call(request, selected);
        if (result.connection.connectionId !== connectionId || !result.connection.connected)
          throw new Error(
            'The organization connection could not be confirmed. Reopen connections to check its status.'
          );
        return result;
      }
      return call(
        request,
        z.object({
          status: z.literal(
            { disconnect: 'disconnected', forget: 'forgotten', revoke: 'revoked' }[type]
          ),
        })
      );
    },
  };
}
