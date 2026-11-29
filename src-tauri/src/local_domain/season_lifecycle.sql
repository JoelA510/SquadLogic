ALTER TABLE local_seasons ADD COLUMN status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','active','completed'));
ALTER TABLE local_seasons ADD COLUMN status_inferred INTEGER NOT NULL DEFAULT 0 CHECK(status_inferred IN (0,1));
ALTER TABLE local_seasons ADD COLUMN age_cutoff_mode TEXT NOT NULL DEFAULT 'school_year_aug_jul' CHECK(age_cutoff_mode IN ('school_year_aug_jul','birth_year','custom'));
ALTER TABLE local_seasons ADD COLUMN age_cutoff_month INTEGER;
ALTER TABLE local_seasons ADD COLUMN age_cutoff_day INTEGER;
-- Older builds had a selected season and no completion state. Keep all old data editable.
UPDATE local_seasons SET status_inferred=1 WHERE id IN (SELECT id FROM local_seasons);
UPDATE local_seasons SET status='active' WHERE id IN (SELECT season_id FROM local_leagues);
CREATE UNIQUE INDEX local_one_active_season ON local_seasons(league_id) WHERE status='active';
