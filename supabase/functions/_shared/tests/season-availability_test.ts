import { assertEquals } from 'https://deno.land/std@0.203.0/assert/mod.ts';
import { checkPracticeSeasonSlots } from '../engines/season-availability.ts';

Deno.test(
  'season selection applies to both the actual slot and its base on every practice run',
  () => {
    const reserved = crypto.randomUUID();
    const open = crypto.randomUUID();
    const result = {
      data: { practiceSlots: [reserved], gameSlots: [open], blackouts: [] },
      error: null,
    };
    assertEquals(checkPracticeSeasonSlots(result, [{ id: open }]), null);
    assertEquals(checkPracticeSeasonSlots(result, [{ id: reserved.toUpperCase() }])?.status, 409);
    assertEquals(
      checkPracticeSeasonSlots(result, [{ id: open, baseSlotId: reserved }])?.status,
      409
    );
    assertEquals(
      checkPracticeSeasonSlots({ data: { practiceSlots: [] }, error: null }, [])?.status,
      503
    );
    assertEquals(
      checkPracticeSeasonSlots(
        { data: null, error: { code: '42501', message: 'Membership required' } },
        []
      )?.status,
      503
    );
    assertEquals(
      checkPracticeSeasonSlots(
        { data: null, error: { code: '42883', message: 'missing unrelated procedure' } },
        []
      )?.status,
      503
    );
    assertEquals(
      checkPracticeSeasonSlots(
        {
          data: null,
          error: { code: 'PGRST202', message: 'Missing get_season_availability_exclusions' },
        },
        []
      ),
      null
    );
  }
);
