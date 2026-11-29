-- Who approved/rejected a pack photo, when, and why.

ALTER TABLE product_image_submissions
  ADD COLUMN IF NOT EXISTS reviewed_by   uuid REFERENCES auth.users (id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS reviewed_at   timestamptz,
  ADD COLUMN IF NOT EXISTS reject_reason text;

CREATE OR REPLACE FUNCTION public.stamp_image_submission_review()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status AND NEW.status IN ('approved', 'rejected') THEN
    NEW.reviewed_by := COALESCE(auth.uid(), NEW.reviewed_by);
    NEW.reviewed_at := now();
  END IF;
  IF NEW.status <> 'rejected' THEN
    NEW.reject_reason := NULL;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS stamp_image_submission_review ON product_image_submissions;
CREATE TRIGGER stamp_image_submission_review
  BEFORE UPDATE ON product_image_submissions
  FOR EACH ROW EXECUTE FUNCTION public.stamp_image_submission_review();

CREATE INDEX IF NOT EXISTS idx_product_image_submissions_status_created
  ON product_image_submissions (status, created_at DESC);
