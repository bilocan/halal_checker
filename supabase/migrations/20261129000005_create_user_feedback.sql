-- In-app "Provide feedback" now reaches the server (was SharedPreferences only).
-- Attachments live in the private user-uploads bucket under {uid}/feedback/.

CREATE TABLE IF NOT EXISTS public.user_feedback (
  id               bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_at       timestamptz NOT NULL DEFAULT now(),
  user_id          uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  barcode          text,
  product_name     text,
  message          text NOT NULL CHECK (char_length(btrim(message)) BETWEEN 1 AND 4000),
  attachment_paths text[] NOT NULL DEFAULT '{}' CHECK (cardinality(attachment_paths) <= 5),
  app_version      text,
  platform         text,
  status           text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'read', 'resolved')),
  reviewed_by      uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  reviewed_at      timestamptz
);

CREATE INDEX IF NOT EXISTS idx_user_feedback_status_created
  ON public.user_feedback (status, created_at DESC);

ALTER TABLE public.user_feedback ENABLE ROW LEVEL SECURITY;

-- Anyone may send feedback; attachments only when signed in and only own paths.
DROP POLICY IF EXISTS "Anyone can send feedback" ON public.user_feedback;
CREATE POLICY "Anyone can send feedback"
  ON public.user_feedback FOR INSERT
  TO anon, authenticated
  WITH CHECK (
    status = 'new'
    AND reviewed_by IS NULL
    AND reviewed_at IS NULL
    AND (user_id IS NULL OR user_id = auth.uid())
    AND (
      cardinality(attachment_paths) = 0
      OR (
        auth.uid() IS NOT NULL
        AND NOT EXISTS (
          SELECT 1 FROM unnest(attachment_paths) p
          WHERE p NOT LIKE auth.uid()::text || '/feedback/%'
        )
      )
    )
  );

DROP POLICY IF EXISTS "Admins can read feedback" ON public.user_feedback;
CREATE POLICY "Admins can read feedback"
  ON public.user_feedback FOR SELECT
  TO authenticated
  USING (public.is_admin());

DROP POLICY IF EXISTS "Admins can update feedback" ON public.user_feedback;
CREATE POLICY "Admins can update feedback"
  ON public.user_feedback FOR UPDATE
  TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

CREATE OR REPLACE FUNCTION public.stamp_user_feedback_review()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.reviewed_by := COALESCE(auth.uid(), NEW.reviewed_by);
    NEW.reviewed_at := now();
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS stamp_user_feedback_review ON public.user_feedback;
CREATE TRIGGER stamp_user_feedback_review
  BEFORE UPDATE ON public.user_feedback
  FOR EACH ROW EXECUTE FUNCTION public.stamp_user_feedback_review();

DROP TRIGGER IF EXISTS audit_admin_change ON public.user_feedback;
CREATE TRIGGER audit_admin_change
  AFTER INSERT OR UPDATE OR DELETE ON public.user_feedback
  FOR EACH ROW EXECUTE FUNCTION public.audit_admin_change();
