-- Tell the website to drop its cached product page when a verdict, image, or
-- name changes — whatever made the change (app admin, web admin, edge
-- re-analysis, retest apply).
--
-- Config (prod checklist):
--   INSERT INTO app_config (key, value) VALUES ('web_url', 'https://<site>') ...;
--   SELECT vault.create_secret('<secret>', 'web_revalidate_secret');
--   Vercel env: REVALIDATE_SECRET=<secret>
-- Without both, the trigger does nothing (local `supabase db reset` keeps working).

CREATE OR REPLACE FUNCTION public.notify_web_revalidate(p_barcode text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url    text;
  v_secret text;
BEGIN
  SELECT value INTO v_url FROM app_config WHERE key = 'web_url' LIMIT 1;
  IF v_url IS NULL OR v_url = '' THEN
    RETURN;
  END IF;

  BEGIN
    SELECT decrypted_secret INTO v_secret
      FROM vault.decrypted_secrets
     WHERE name = 'web_revalidate_secret'
     LIMIT 1;
  EXCEPTION WHEN undefined_table OR invalid_schema_name OR insufficient_privilege THEN
    v_secret := NULL;
  END;
  IF v_secret IS NULL OR v_secret = '' THEN
    RETURN;
  END IF;

  PERFORM net.http_post(
    url     := rtrim(v_url, '/') || '/api/revalidate',
    headers := jsonb_build_object(
      'Content-Type',        'application/json',
      'x-revalidate-secret', v_secret
    ),
    body    := jsonb_build_object('barcode', p_barcode)
  );
EXCEPTION WHEN OTHERS THEN
  -- Never block the product write because the website is unreachable.
  RAISE WARNING 'notify_web_revalidate(%) failed: %', p_barcode, SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.notify_web_revalidate(text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.product_analysis_notify_web()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.notify_web_revalidate(NEW.barcode);
  RETURN NULL;
END;
$$;

CREATE OR REPLACE FUNCTION public.products_notify_web()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  PERFORM public.notify_web_revalidate(NEW.barcode);
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.product_analysis_notify_web() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.products_notify_web() FROM PUBLIC, anon, authenticated;

-- Verdict-relevant changes only: analyzed_at changes on every upsert.
DROP TRIGGER IF EXISTS product_analysis_notify_web ON product_analysis;
CREATE TRIGGER product_analysis_notify_web
  AFTER UPDATE ON product_analysis
  FOR EACH ROW
  WHEN (
    OLD.is_halal               IS DISTINCT FROM NEW.is_halal OR
    OLD.is_unknown             IS DISTINCT FROM NEW.is_unknown OR
    OLD.is_non_food            IS DISTINCT FROM NEW.is_non_food OR
    OLD.admin_verdict          IS DISTINCT FROM NEW.admin_verdict OR
    OLD.haram_ingredients      IS DISTINCT FROM NEW.haram_ingredients OR
    OLD.suspicious_ingredients IS DISTINCT FROM NEW.suspicious_ingredients OR
    OLD.haram_labels           IS DISTINCT FROM NEW.haram_labels OR
    OLD.suspicious_labels      IS DISTINCT FROM NEW.suspicious_labels OR
    OLD.haram_additives        IS DISTINCT FROM NEW.haram_additives OR
    OLD.suspicious_additives   IS DISTINCT FROM NEW.suspicious_additives OR
    OLD.explanation            IS DISTINCT FROM NEW.explanation
  )
  EXECUTE FUNCTION public.product_analysis_notify_web();

-- New rows: the site may have cached a "not found" for this barcode.
DROP TRIGGER IF EXISTS products_notify_web_insert ON products;
CREATE TRIGGER products_notify_web_insert
  AFTER INSERT ON products
  FOR EACH ROW
  EXECUTE FUNCTION public.products_notify_web();

DROP TRIGGER IF EXISTS products_notify_web_update ON products;
CREATE TRIGGER products_notify_web_update
  AFTER UPDATE ON products
  FOR EACH ROW
  WHEN (
    OLD.name                  IS DISTINCT FROM NEW.name OR
    OLD.ingredients           IS DISTINCT FROM NEW.ingredients OR
    OLD.labels                IS DISTINCT FROM NEW.labels OR
    OLD.image_url             IS DISTINCT FROM NEW.image_url OR
    OLD.image_front_url       IS DISTINCT FROM NEW.image_front_url OR
    OLD.image_ingredients_url IS DISTINCT FROM NEW.image_ingredients_url OR
    OLD.image_nutrition_url   IS DISTINCT FROM NEW.image_nutrition_url OR
    OLD.requires_halal_cert   IS DISTINCT FROM NEW.requires_halal_cert
  )
  EXECUTE FUNCTION public.products_notify_web();
