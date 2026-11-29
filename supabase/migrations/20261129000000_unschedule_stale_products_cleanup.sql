-- Stop the weekly `cleanup-stale-products` job (20240101000005).
--
-- It has failed every run since 2026-07-19 (FK violation on
-- ingredient_contributions_barcode_fkey) and, if it ever succeeded, it would
-- delete most of the catalogue: `fetched_at` is never refreshed on cache hits,
-- so "fetched > 90 days ago" includes popular, curated and admin-approved
-- products. The DB is far below the free-tier size limit, so no cleanup is
-- needed for now. A future cleanup must key on a last-seen timestamp that
-- cache hits update.

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'cleanup-stale-products') THEN
    PERFORM cron.unschedule('cleanup-stale-products');
  END IF;
END;
$$;
