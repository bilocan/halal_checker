-- Admin helpers, RLS hardening, and the admin audit log ("who changed what").
--
-- Audit capture model:
--   * A generic AFTER trigger (audit_admin_change) logs writes made with a user
--     JWT whose profile role is moderator/admin/superadmin. Anonymous, service-role,
--     pg_net and cron writes have auth.uid() = NULL and are skipped, so the
--     high-volume lookup-product upserts never reach the log.
--   * Cascaded writes from other triggers (pg_trigger_depth() > 1) are skipped,
--     e.g. the photo-approval trigger writing products/product_analysis.
--   * RPCs can label an event via set_config('audit.action', ..., true) /
--     set_config('audit.note', ..., true), or suppress trigger rows with
--     set_config('audit.skip', 'on', true) and insert one summary row themselves.
--   * Paths that must stay on the service role (web rbac, rules upload, edge
--     functions acting for a known caller) call log_admin_action_as(), which only
--     the service role may execute.

-- ---------------------------------------------------------------------------
-- 1. Role helpers
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM profiles
    WHERE id = auth.uid() AND role IN ('admin', 'superadmin')
  );
$$;

CREATE OR REPLACE FUNCTION public.is_superadmin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM profiles
    WHERE id = auth.uid() AND role = 'superadmin'
  );
$$;

REVOKE ALL ON FUNCTION public.is_admin() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.is_superadmin() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_superadmin() TO anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. RLS hardening
-- ---------------------------------------------------------------------------

-- Any authenticated user could approve a contribution (USING true) and thereby
-- overwrite a product's ingredients. Restrict status changes to admins.
DROP POLICY IF EXISTS "Authenticated users can update ingredient contribution status" ON ingredient_contributions;
DROP POLICY IF EXISTS "Admins can update ingredient contributions" ON ingredient_contributions;
CREATE POLICY "Admins can update ingredient contributions"
  ON ingredient_contributions FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- Anyone could insert a row already marked 'approved', which the
-- restore_approved_ingredients_on_product_write trigger would then apply.
DROP POLICY IF EXISTS "Anyone can submit ingredient contributions" ON ingredient_contributions;
CREATE POLICY "Anyone can submit ingredient contributions"
  ON ingredient_contributions FOR INSERT
  TO anon, authenticated
  WITH CHECK (status = 'pending' OR public.is_admin());

-- Admin write access to keywords / keyword_suggestions so the web admin can use
-- the caller's session (and therefore be audited) instead of the service role.
DROP POLICY IF EXISTS "Admins can insert keywords" ON keywords;
CREATE POLICY "Admins can insert keywords"
  ON keywords FOR INSERT TO authenticated
  WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Admins can update keywords" ON keywords;
CREATE POLICY "Admins can update keywords"
  ON keywords FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Admins can delete keywords" ON keywords;
CREATE POLICY "Admins can delete keywords"
  ON keywords FOR DELETE TO authenticated
  USING (public.is_admin());

DROP POLICY IF EXISTS "Admins can read keyword suggestions" ON keyword_suggestions;
CREATE POLICY "Admins can read keyword suggestions"
  ON keyword_suggestions FOR SELECT TO authenticated
  USING (public.is_admin());

DROP POLICY IF EXISTS "Admins can update keyword suggestions" ON keyword_suggestions;
CREATE POLICY "Admins can update keyword suggestions"
  ON keyword_suggestions FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Admins can delete keyword suggestions" ON keyword_suggestions;
CREATE POLICY "Admins can delete keyword suggestions"
  ON keyword_suggestions FOR DELETE TO authenticated
  USING (public.is_admin());

-- ---------------------------------------------------------------------------
-- 3. Audit log table
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.admin_audit_log (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_at     timestamptz NOT NULL DEFAULT now(),
  actor_id       uuid,
  actor_email    text,
  actor_role     text,
  action         text NOT NULL,
  entity         text NOT NULL,
  entity_id      text,
  barcode        text,
  old_data       jsonb,
  new_data       jsonb,
  changed_fields text[] NOT NULL DEFAULT '{}',
  source         text NOT NULL DEFAULT 'db',
  note           text
);

CREATE INDEX IF NOT EXISTS idx_admin_audit_log_created_at ON public.admin_audit_log (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_admin_audit_log_actor      ON public.admin_audit_log (actor_id);
CREATE INDEX IF NOT EXISTS idx_admin_audit_log_entity     ON public.admin_audit_log (entity, entity_id);
CREATE INDEX IF NOT EXISTS idx_admin_audit_log_barcode    ON public.admin_audit_log (barcode);

ALTER TABLE public.admin_audit_log ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Superadmins can read audit log" ON public.admin_audit_log;
CREATE POLICY "Superadmins can read audit log"
  ON public.admin_audit_log FOR SELECT
  TO authenticated
  USING (public.is_superadmin());
-- No INSERT/UPDATE/DELETE policies: rows are written only by SECURITY DEFINER
-- functions below (and the service role).

-- ---------------------------------------------------------------------------
-- 4. Internal writer + public helpers
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public._audit_insert(
  p_actor_id  uuid,
  p_action    text,
  p_entity    text,
  p_entity_id text,
  p_barcode   text,
  p_old       jsonb,
  p_new       jsonb,
  p_changed   text[],
  p_source    text,
  p_note      text
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email text;
  v_role  text;
  v_id    bigint;
BEGIN
  IF p_actor_id IS NOT NULL THEN
    SELECT u.email INTO v_email FROM auth.users u WHERE u.id = p_actor_id;
    SELECT p.role  INTO v_role  FROM profiles p   WHERE p.id = p_actor_id;
  END IF;

  INSERT INTO admin_audit_log (
    actor_id, actor_email, actor_role, action, entity, entity_id, barcode,
    old_data, new_data, changed_fields, source, note
  ) VALUES (
    p_actor_id, v_email, v_role, p_action, p_entity, p_entity_id, p_barcode,
    p_old, p_new, COALESCE(p_changed, '{}'), COALESCE(p_source, 'db'), p_note
  )
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION public._audit_insert(uuid, text, text, text, text, jsonb, jsonb, text[], text, text)
  FROM PUBLIC, anon, authenticated;

-- Service-role only: lets trusted server code (web server actions after
-- requireAdmin, edge functions after verifying the caller) attribute a write
-- made with the service role to the real admin.
CREATE OR REPLACE FUNCTION public.log_admin_action_as(
  p_actor_id  uuid,
  p_action    text,
  p_entity    text,
  p_entity_id text DEFAULT NULL,
  p_barcode   text DEFAULT NULL,
  p_old       jsonb DEFAULT NULL,
  p_new       jsonb DEFAULT NULL,
  p_note      text DEFAULT NULL,
  p_source    text DEFAULT 'web'
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_changed text[];
BEGIN
  IF p_old IS NOT NULL AND p_new IS NOT NULL THEN
    SELECT COALESCE(array_agg(n.key ORDER BY n.key), '{}')
      INTO v_changed
      FROM jsonb_each(p_new) n
     WHERE n.value IS DISTINCT FROM (p_old -> n.key);
  ELSE
    SELECT COALESCE(array_agg(k ORDER BY k), '{}')
      INTO v_changed
      FROM jsonb_object_keys(COALESCE(p_new, p_old, '{}'::jsonb)) k;
  END IF;

  RETURN public._audit_insert(
    p_actor_id, p_action, p_entity, p_entity_id, p_barcode,
    p_old, p_new, v_changed, p_source, p_note
  );
END;
$$;

REVOKE ALL ON FUNCTION public.log_admin_action_as(uuid, text, text, text, text, jsonb, jsonb, text, text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.log_admin_action_as(uuid, text, text, text, text, jsonb, jsonb, text, text)
  TO service_role;

-- ---------------------------------------------------------------------------
-- 5. Generic audit trigger
--    TG_ARGV[0] (optional): comma-separated column whitelist. When given, an
--    UPDATE is logged only if one of these columns changed (e.g. profiles.role).
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.audit_admin_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid       uuid := auth.uid();
  v_role      text;
  v_row       jsonb;
  v_old_full  jsonb;
  v_new_full  jsonb;
  v_old       jsonb;
  v_new       jsonb;
  v_changed   text[];
  v_watch     text[];
  v_action    text;
  v_entity_id text;
  -- Columns that change on every write and carry no admin intent.
  v_noise     text[] := ARRAY['updated_at', 'analyzed_at', 'last_analysed_at'];
BEGIN
  IF pg_trigger_depth() > 1 THEN
    RETURN NULL;
  END IF;
  IF current_setting('audit.skip', true) = 'on' THEN
    RETURN NULL;
  END IF;
  IF v_uid IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT role INTO v_role FROM profiles WHERE id = v_uid;
  IF v_role IS NULL OR v_role NOT IN ('moderator', 'admin', 'superadmin') THEN
    RETURN NULL;
  END IF;

  IF TG_OP = 'INSERT' THEN
    v_new_full := to_jsonb(NEW);
    v_row      := v_new_full;
    v_new      := v_new_full;
    SELECT COALESCE(array_agg(k ORDER BY k), '{}') INTO v_changed FROM jsonb_object_keys(v_new) k;
  ELSIF TG_OP = 'DELETE' THEN
    v_old_full := to_jsonb(OLD);
    v_row      := v_old_full;
    v_old      := v_old_full;
    SELECT COALESCE(array_agg(k ORDER BY k), '{}') INTO v_changed FROM jsonb_object_keys(v_old) k;
  ELSE
    v_old_full := to_jsonb(OLD);
    v_new_full := to_jsonb(NEW);
    v_row      := v_new_full;
    SELECT COALESCE(array_agg(n.key ORDER BY n.key), '{}')
      INTO v_changed
      FROM jsonb_each(v_new_full) n
     WHERE n.value IS DISTINCT FROM (v_old_full -> n.key);

    -- Nothing meaningful changed.
    IF NOT EXISTS (SELECT 1 FROM unnest(v_changed) c WHERE c <> ALL (v_noise)) THEN
      RETURN NULL;
    END IF;

    IF TG_NARGS > 0 AND TG_ARGV[0] <> '' THEN
      v_watch := string_to_array(TG_ARGV[0], ',');
      IF NOT (v_changed && v_watch) THEN
        RETURN NULL;
      END IF;
    END IF;

    SELECT jsonb_object_agg(c, v_old_full -> c), jsonb_object_agg(c, v_new_full -> c)
      INTO v_old, v_new
      FROM unnest(v_changed) c;
  END IF;

  v_entity_id := COALESCE(
    v_row ->> 'id',
    v_row ->> 'barcode',
    v_row ->> 'key',
    NULLIF(concat_ws(':', v_row ->> 'role', v_row ->> 'operation_id'), '')
  );

  v_action := COALESCE(
    NULLIF(current_setting('audit.action', true), ''),
    TG_TABLE_NAME || '.' || lower(TG_OP)
  );

  PERFORM public._audit_insert(
    v_uid,
    v_action,
    TG_TABLE_NAME,
    v_entity_id,
    v_row ->> 'barcode',
    v_old,
    v_new,
    v_changed,
    COALESCE(NULLIF(current_setting('audit.source', true), ''), 'db'),
    NULLIF(current_setting('audit.note', true), '')
  );

  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.audit_admin_change() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 6. Attach to admin-relevant tables
-- ---------------------------------------------------------------------------

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'product_image_submissions',
    'product_reports',
    'product_analysis',
    'products',
    'keywords',
    'keyword_suggestions',
    'ingredient_contributions',
    'ingredient_reports',
    'ai_ingredient_requests',
    'app_config',
    'role_operations',
    'events'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('DROP TRIGGER IF EXISTS audit_admin_change ON public.%I', t);
      EXECUTE format(
        'CREATE TRIGGER audit_admin_change AFTER INSERT OR UPDATE OR DELETE ON public.%I
           FOR EACH ROW EXECUTE FUNCTION public.audit_admin_change()',
        t
      );
    END IF;
  END LOOP;
END;
$$;

-- profiles: only role changes are admin operations.
DROP TRIGGER IF EXISTS audit_admin_change ON public.profiles;
CREATE TRIGGER audit_admin_change
  AFTER UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.audit_admin_change('role');
