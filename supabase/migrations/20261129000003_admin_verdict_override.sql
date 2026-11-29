-- Explicit admin verdict override + RPCs to apply/reject wrong-result reports.
--
-- product_analysis.admin_verdict wins over the computed verdict in every
-- consumer (web getHalalStatus, app ProductVerdict.outcome, edge toProduct).
-- lookup-product / retest upserts never list these columns, so re-analysis
-- keeps the override. For old app versions (which ignore admin_verdict) the
-- RPC also dual-writes the legacy flags where that is unambiguous.
--
-- is_managed is intentionally NOT set: it freezes products and would hide
-- future engine fixes behind a stale verdict.

ALTER TABLE product_analysis
  ADD COLUMN IF NOT EXISTS admin_verdict    text,
  ADD COLUMN IF NOT EXISTS admin_verdict_by uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS admin_verdict_at timestamptz;

ALTER TABLE product_analysis DROP CONSTRAINT IF EXISTS product_analysis_admin_verdict_check;
ALTER TABLE product_analysis ADD CONSTRAINT product_analysis_admin_verdict_check
  CHECK (admin_verdict IS NULL OR admin_verdict IN (
    'halal', 'haram', 'suspicious', 'requires_cert', 'non_food', 'unknown'
  ));

-- Recreate products_full exposing the override (not who set it).
DROP VIEW IF EXISTS products_full;
CREATE OR REPLACE VIEW products_full AS
SELECT
  p.barcode, p.name, p.ingredients, p.ingredient_source,
  p.fetched_at, p.updated_at, p.last_analysed_at,
  p.labels, p.image_url, p.image_front_url, p.image_ingredients_url,
  p.image_nutrition_url, p.requires_halal_cert, p.is_managed, p.is_non_food,
  p.gemini_web_ingredient_lookup_at,
  p.gemini_web_ingredient_lookup_name_key,
  p.display_lang,
  p.brand, p.quantity, p.categories_tags, p.additives_tags,
  p.allergens_tags, p.traces_tags, p.tags_version,
  COALESCE(pa.is_halal,               false)       AS is_halal,
  COALESCE(pa.is_unknown,             true)        AS is_unknown,
  COALESCE(pa.haram_ingredients,      '[]'::jsonb) AS haram_ingredients,
  COALESCE(pa.suspicious_ingredients, '[]'::jsonb) AS suspicious_ingredients,
  COALESCE(pa.ingredient_warnings,    '{}'::jsonb) AS ingredient_warnings,
  COALESCE(pa.haram_labels,           '[]'::jsonb) AS haram_labels,
  COALESCE(pa.suspicious_labels,      '[]'::jsonb) AS suspicious_labels,
  COALESCE(pa.label_warnings,         '{}'::jsonb) AS label_warnings,
  COALESCE(pa.haram_additives,        '[]'::jsonb) AS haram_additives,
  COALESCE(pa.suspicious_additives,   '[]'::jsonb) AS suspicious_additives,
  COALESCE(pa.additive_warnings,      '{}'::jsonb) AS additive_warnings,
  COALESCE(pa.analyzed_by_ai,         false)       AS analyzed_by_ai,
  COALESCE(pa.explanation,            '')          AS explanation,
  pa.keyword_match_source,
  COALESCE(pa.keyword_match_origins,   '{}'::jsonb) AS keyword_match_origins,
  COALESCE(pa.keyword_match_languages, '{}'::jsonb) AS keyword_match_languages,
  pa.halal_cert_match_term,
  pa.halal_cert_match_lang,
  pa.analyze_lang,
  pa.admin_verdict,
  pa.admin_verdict_at
FROM products p
LEFT JOIN product_analysis pa ON p.barcode = pa.barcode;

GRANT SELECT ON products_full TO anon, authenticated;

-- ---------------------------------------------------------------------------
-- Internal: set (or clear, when p_verdict IS NULL) the override for a barcode.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public._set_admin_verdict(
  p_barcode      text,
  p_verdict      text,
  p_product_name text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Reports can target barcodes that were never cached (direct OFF fallback).
  INSERT INTO products (barcode, name, ingredients, labels)
  VALUES (
    p_barcode,
    COALESCE(NULLIF(BTRIM(p_product_name), ''), 'Product ' || p_barcode),
    '[]'::jsonb,
    '[]'::jsonb
  )
  ON CONFLICT (barcode) DO NOTHING;

  INSERT INTO product_analysis (barcode)
  VALUES (p_barcode)
  ON CONFLICT (barcode) DO NOTHING;

  UPDATE product_analysis
     SET admin_verdict    = p_verdict,
         admin_verdict_by = CASE WHEN p_verdict IS NULL THEN NULL ELSE auth.uid() END,
         admin_verdict_at = CASE WHEN p_verdict IS NULL THEN NULL ELSE now() END
   WHERE barcode = p_barcode;

  -- Legacy dual-write for clients that do not know admin_verdict yet.
  IF p_verdict = 'halal' THEN
    UPDATE product_analysis
       SET is_halal = true, is_unknown = false, is_non_food = false,
           haram_ingredients = '[]', suspicious_ingredients = '[]',
           haram_labels = '[]', suspicious_labels = '[]',
           haram_additives = '[]', suspicious_additives = '[]'
     WHERE barcode = p_barcode;
  ELSIF p_verdict IN ('haram', 'suspicious', 'requires_cert') THEN
    UPDATE product_analysis
       SET is_halal = false, is_unknown = false, is_non_food = false
     WHERE barcode = p_barcode;
  ELSIF p_verdict = 'unknown' THEN
    UPDATE product_analysis
       SET is_unknown = true
     WHERE barcode = p_barcode;
  ELSIF p_verdict = 'non_food' THEN
    UPDATE product_analysis
       SET is_non_food = true
     WHERE barcode = p_barcode;
  END IF;

  -- Bump last_analysed_at so app caches refresh (ProductService staleness check).
  UPDATE products
     SET last_analysed_at = now(),
         requires_halal_cert = CASE
           WHEN p_verdict = 'requires_cert' THEN true
           WHEN p_verdict IN ('halal', 'haram') THEN false
           ELSE requires_halal_cert
         END,
         is_non_food = CASE
           WHEN p_verdict = 'non_food' THEN true
           WHEN p_verdict IS NOT NULL THEN false
           ELSE is_non_food
         END
   WHERE barcode = p_barcode;
END;
$$;

REVOKE ALL ON FUNCTION public._set_admin_verdict(text, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._verdict_snapshot(p_barcode text)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT jsonb_build_object(
    'admin_verdict',       pf.admin_verdict,
    'is_halal',            pf.is_halal,
    'is_unknown',          pf.is_unknown,
    'is_non_food',         pf.is_non_food,
    'requires_halal_cert', pf.requires_halal_cert,
    'haram_count',         jsonb_array_length(pf.haram_ingredients)
                             + jsonb_array_length(pf.haram_labels)
                             + jsonb_array_length(pf.haram_additives),
    'suspicious_count',    jsonb_array_length(pf.suspicious_ingredients)
                             + jsonb_array_length(pf.suspicious_labels)
                             + jsonb_array_length(pf.suspicious_additives)
  )
  FROM products_full pf
  WHERE pf.barcode = p_barcode;
$$;

REVOKE ALL ON FUNCTION public._verdict_snapshot(text) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- admin_apply_report: approve (apply expected verdict) or reject a report.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.admin_apply_report(
  p_report_id  bigint,
  p_decision   text,
  p_admin_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r         product_reports%ROWTYPE;
  v_verdict text;
  v_before  jsonb;
  v_after   jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'forbidden: admin only' USING ERRCODE = '42501';
  END IF;
  IF p_decision NOT IN ('approve', 'reject') THEN
    RAISE EXCEPTION 'decision must be approve or reject';
  END IF;

  SELECT * INTO r FROM product_reports WHERE id = p_report_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'report % not found', p_report_id;
  END IF;
  IF r.status <> 'pending' THEN
    RAISE EXCEPTION 'report % already %', p_report_id, r.status;
  END IF;

  -- One summary audit row instead of one per touched table.
  PERFORM set_config('audit.skip', 'on', true);

  v_before := public._verdict_snapshot(r.barcode);

  IF p_decision = 'approve' THEN
    v_verdict := CASE lower(replace(r.expected_result, '-', '_'))
      WHEN 'not_halal' THEN 'haram'
      ELSE lower(replace(r.expected_result, '-', '_'))
    END;
    PERFORM public._set_admin_verdict(r.barcode, v_verdict, r.product_name);
  END IF;

  UPDATE product_reports
     SET status      = CASE WHEN p_decision = 'approve' THEN 'approved' ELSE 'rejected' END,
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         review_note = NULLIF(BTRIM(p_admin_note), '')
   WHERE id = p_report_id;

  v_after := public._verdict_snapshot(r.barcode);

  PERFORM public._audit_insert(
    auth.uid(),
    'report.' || p_decision,
    'product_reports',
    r.id::text,
    r.barcode,
    jsonb_build_object('status', r.status, 'verdict', v_before),
    jsonb_build_object(
      'status', CASE WHEN p_decision = 'approve' THEN 'approved' ELSE 'rejected' END,
      'expected_result', r.expected_result,
      'verdict', v_after
    ),
    ARRAY['status', 'verdict'],
    COALESCE(NULLIF(current_setting('audit.source', true), ''), 'web'),
    NULLIF(BTRIM(p_admin_note), '')
  );

  PERFORM set_config('audit.skip', 'off', true);

  RETURN jsonb_build_object('barcode', r.barcode, 'before', v_before, 'after', v_after);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_apply_report(bigint, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_apply_report(bigint, text, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- admin_clear_verdict: undo an override (engine verdict applies again).
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.admin_clear_verdict(p_barcode text, p_admin_note text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_before jsonb;
  v_after  jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'forbidden: admin only' USING ERRCODE = '42501';
  END IF;

  PERFORM set_config('audit.skip', 'on', true);

  v_before := public._verdict_snapshot(p_barcode);
  IF v_before IS NULL THEN
    RAISE EXCEPTION 'product % not found', p_barcode;
  END IF;

  UPDATE product_analysis
     SET admin_verdict = NULL, admin_verdict_by = NULL, admin_verdict_at = NULL
   WHERE barcode = p_barcode;

  -- Mark stale so the next lookup re-runs the rules on stored data
  -- (lookup-product: updated_at > last_analysed_at).
  UPDATE products
     SET updated_at = now(),
         last_analysed_at = now() - interval '1 second'
   WHERE barcode = p_barcode;

  v_after := public._verdict_snapshot(p_barcode);

  PERFORM public._audit_insert(
    auth.uid(), 'verdict.clear', 'product_analysis', p_barcode, p_barcode,
    jsonb_build_object('verdict', v_before), jsonb_build_object('verdict', v_after),
    ARRAY['admin_verdict'],
    COALESCE(NULLIF(current_setting('audit.source', true), ''), 'web'),
    NULLIF(BTRIM(p_admin_note), '')
  );

  PERFORM set_config('audit.skip', 'off', true);

  RETURN jsonb_build_object('barcode', p_barcode, 'before', v_before, 'after', v_after);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_clear_verdict(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_clear_verdict(text, text) TO authenticated;
