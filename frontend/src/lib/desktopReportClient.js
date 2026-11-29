import { z } from 'zod';
import { invokeDesktop } from './desktopNative.js';

const exportContext = z.strictObject({
  leagueId: z.uuid(),
  seasonId: z.uuid(),
  expectedRevision: z.number().int().nonnegative(),
  operationId: z.uuid(),
  reportKind: z.enum(['master', 'team', 'games', 'practices', 'equipment', 'calendar', 'roster']),
});
const receipt = z.discriminatedUnion('status', [
  z.object({ status: z.literal('canceled') }),
  z.object({
    status: z.literal('saved'),
    fileName: z.string().min(1),
    sha256: z.string().regex(/^[a-f0-9]{64}$/),
    byteLength: z.number().int().positive(),
    revision: z.number().int().nonnegative().optional(),
    historyId: z.uuid().optional(),
    historyWarning: z.string().min(1).max(2000).optional(),
  }),
]);
export function createDesktopReportClient(session, invoke = invokeDesktop) {
  return {
    async save({ format, content }, title, context = undefined) {
      const ext = z.enum(['csv', 'ics']).parse(format);
      const basename = Array.from(String(title), (c) => (c.codePointAt(0) < 32 ? ' ' : c))
        .join('')
        .replace(/[<>:"/\\|?*]/g, ' ')
        .trim()
        .slice(0, 95);
      const suggestedName = 'SquadLogic ' + (basename || 'report') + '.' + ext;
      const bytes = new TextEncoder().encode(content);
      const expected = Array.from(
        new Uint8Array(await crypto.subtle.digest('SHA-256', bytes)),
        (b) => b.toString(16).padStart(2, '0')
      ).join('');
      const res = receipt.safeParse(
        await invoke('local_save_report', {
          session,
          format: ext,
          suggestedName,
          content,
          ...(context ? { context: exportContext.parse(context) } : {}),
        })
      );
      if (
        !res.success ||
        (res.data.status === 'saved' &&
          (res.data.sha256 !== expected || res.data.byteLength !== bytes.length))
      )
        throw Error('The saved report could not be verified. Choose a new filename and try again.');
      if (
        context &&
        res.data.status === 'saved' &&
        !res.data.historyWarning &&
        (!res.data.historyId || res.data.revision !== context.expectedRevision + 1)
      ) {
        return {
          ...res.data,
          historyWarning: 'The file is verified. Its export history could not be confirmed.',
        };
      }
      return res.data;
    },
  };
}
