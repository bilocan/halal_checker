-- Wrong-result reports: review status, reporter, photos; private user-uploads bucket.
--
-- Reports are no longer deleted on approve/reject. They keep a status plus
-- reviewer metadata so the admin decision stays traceable.

ALTER TABLE product_reports
  ADD COLUMN IF NOT EXISTS status      text   NOT NULL DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS photo_paths text[] NOT NULL DEFAULT '{}',
  ADD COLUMN IF NOT EXISTS user_id     uuid   REFERENCES auth.users (id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS client_version text,
  ADD COLUMN IF NOT EXISTS reviewed_by uuid   REFERENCES auth.users (id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS reviewed_at timestamptz,
  ADD COLUMN IF NOT EXISTS review_note text;

ALTER TABLE product_reports DROP CONSTRAINT IF EXISTS product_reports_status_check;
ALTER TABLE product_reports ADD CONSTRAINT product_reports_status_check
  CHECK (status IN ('pending', 'approved', 'rejected'));

-- 'not_halal' kept for legacy web submissions; new clients send 'haram'.
ALTER TABLE product_reports DROP CONSTRAINT IF EXISTS product_reports_expected_result_check;
ALTER TABLE product_reports ADD CONSTRAINT product_reports_expected_result_check
  CHECK (expected_result IN (
    'halal', 'haram', 'not_halal', 'suspicious', 'requires_cert', 'non_food', 'unknown'
  ));

ALTER TABLE product_reports DROP CONSTRAINT IF EXISTS product_reports_photo_paths_max;
ALTER TABLE product_reports ADD CONSTRAINT product_reports_photo_paths_max
  CHECK (cardinality(photo_paths) <= 3);

CREATE INDEX IF NOT EXISTS idx_product_reports_status_created
  ON product_reports (status, created_at DESC);

-- Admins read and review reports with their own session (web admin, audit trigger).
DROP POLICY IF EXISTS "Admins can read reports" ON product_reports;
CREATE POLICY "Admins can read reports"
  ON product_reports FOR SELECT
  TO authenticated
  USING (public.is_admin());

-- ---------------------------------------------------------------------------
-- Private bucket for report photos and feedback attachments.
-- Layout: {auth.uid()}/reports/<file>   {auth.uid()}/feedback/<file>
-- ---------------------------------------------------------------------------

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'user-uploads', 'user-uploads', false, 5242880,
  ARRAY['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
ON CONFLICT (id) DO UPDATE
  SET public             = EXCLUDED.public,
      file_size_limit    = EXCLUDED.file_size_limit,
      allowed_mime_types = EXCLUDED.allowed_mime_types;

-- Per-user daily upload cap (abuse guard; the anon key is public).
CREATE OR REPLACE FUNCTION public.user_upload_quota_ok()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, storage
AS $$
  SELECT (
    SELECT count(*)
      FROM storage.objects o
     WHERE o.bucket_id = 'user-uploads'
       AND (storage.foldername(o.name))[1] = auth.uid()::text
       AND o.created_at > now() - interval '1 day'
  ) < 20;
$$;

REVOKE ALL ON FUNCTION public.user_upload_quota_ok() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.user_upload_quota_ok() TO authenticated;

DROP POLICY IF EXISTS "Users upload own files to user-uploads" ON storage.objects;
CREATE POLICY "Users upload own files to user-uploads"
  ON storage.objects FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'user-uploads'
    AND (storage.foldername(name))[1] = auth.uid()::text
    AND (storage.foldername(name))[2] IN ('reports', 'feedback')
    AND public.user_upload_quota_ok()
  );

DROP POLICY IF EXISTS "Admins read user-uploads" ON storage.objects;
CREATE POLICY "Admins read user-uploads"
  ON storage.objects FOR SELECT
  TO authenticated
  USING (bucket_id = 'user-uploads' AND public.is_admin());
