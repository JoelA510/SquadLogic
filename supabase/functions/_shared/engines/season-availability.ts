import { z } from 'zod';

const limits = z
  .object({
    practiceSlots: z.array(z.string().uuid()),
    gameSlots: z.array(z.string().uuid()),
    blackouts: z.array(z.string().uuid()),
  })
  .strict();

/** Compare every submitted practice slot with the caller's current season before solving or verifying. */
export function checkPracticeSeasonSlots(
  result: { data: unknown; error: { code?: string; message?: string } | null },
  slots: readonly { id: string; baseSlotId?: string }[]
): { status: number; code: string; error: string } | null {
  if (result.error) {
    const { code, message } = result.error;
    // Edge can deploy before the migration that adds both the reader and seasonal sharing.
    if (
      (code === 'PGRST202' || code === '42883') &&
      message?.includes('get_season_availability_exclusions')
    )
      return null;
    return {
      status: 503,
      code: 'SEASON_AVAILABILITY_UNREADABLE',
      error: 'The season’s permitted practice slots could not be read. Reload and retry.',
    };
  }
  const parsed = limits.safeParse(result.data);
  if (!parsed.success) {
    return {
      status: 503,
      code: 'SEASON_AVAILABILITY_UNREADABLE',
      error: 'The deployment returned unreadable season availability.',
    };
  }
  const excluded = new Set(parsed.data.practiceSlots.map((id) => id.toLowerCase()));
  if (
    slots.some(
      (slot) =>
        excluded.has(slot.id.toLowerCase()) ||
        (slot.baseSlotId && excluded.has(slot.baseSlotId.toLowerCase()))
    )
  ) {
    return {
      status: 409,
      code: 'PRACTICE_SLOTS_NO_LONGER_AVAILABLE',
      error:
        'A practice slot in this review is unavailable in this season. Reload available slots and review the schedule again.',
    };
  }
  return null;
}
