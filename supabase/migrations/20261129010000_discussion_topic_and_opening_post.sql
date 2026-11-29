-- Discussions need a topic AND an opening message.
--
-- The app's "Start a Discussion" sheet only asked for an optional topic and
-- never created an opening comment. The web thread page then used the first
-- top-level comment as the opening post — whoever wrote it — so an admin's
-- reply was shown as the author's question (discussion 79c18003).
--
-- 1. Empty live comments are soft-deleted, then forbidden.
-- 2. discussions.opening_comment_id makes the opening post explicit
--    (backfilled only with the author's own first comment).
-- 3. start_discussion() creates discussion + opening comment atomically and
--    validates both. Direct inserts stay allowed for app <= 1.3.26 but now
--    require a non-blank title.

-- ---------------------------------------------------------------------------
-- 1. No empty comments
-- ---------------------------------------------------------------------------

UPDATE comments
   SET is_deleted = true
 WHERE NOT is_deleted
   AND char_length(btrim(coalesce(body, ''))) = 0;

ALTER TABLE comments DROP CONSTRAINT IF EXISTS comments_body_not_blank;
ALTER TABLE comments ADD CONSTRAINT comments_body_not_blank
  CHECK (is_deleted OR char_length(btrim(body)) > 0);

-- ---------------------------------------------------------------------------
-- 2. Topic required; explicit opening post
-- ---------------------------------------------------------------------------

ALTER TABLE discussions DROP CONSTRAINT IF EXISTS discussions_title_not_blank;
ALTER TABLE discussions ADD CONSTRAINT discussions_title_not_blank
  CHECK (title IS NOT NULL AND char_length(btrim(title)) > 0) NOT VALID;
-- Validate separately so a legacy untitled row reports clearly instead of
-- silently blocking the migration.
DO $$
BEGIN
  ALTER TABLE discussions VALIDATE CONSTRAINT discussions_title_not_blank;
EXCEPTION WHEN check_violation THEN
  RAISE WARNING 'discussions has untitled rows; constraint left NOT VALID (new rows are still checked)';
END;
$$;

ALTER TABLE discussions
  ADD COLUMN IF NOT EXISTS opening_comment_id uuid REFERENCES comments (id) ON DELETE SET NULL;

-- Backfill: the author's own first top-level, non-empty comment — never
-- someone else's reply.
UPDATE discussions d
   SET opening_comment_id = (
     SELECT c.id
       FROM comments c
      WHERE c.discussion_id = d.id
        AND c.parent_id IS NULL
        AND c.created_by = d.created_by
        AND NOT c.is_deleted
      ORDER BY c.created_at
      LIMIT 1
   )
 WHERE d.opening_comment_id IS NULL;

-- ---------------------------------------------------------------------------
-- 3. Atomic create
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.start_discussion(
  p_barcode      text,
  p_title        text,
  p_body         text,
  p_challenge_id uuid DEFAULT NULL
)
RETURNS discussions
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_title text := btrim(coalesce(p_title, ''));
  v_body  text := btrim(coalesce(p_body, ''));
  v_disc  discussions;
  v_cid   uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'sign in to start a discussion' USING ERRCODE = '42501';
  END IF;
  IF btrim(coalesce(p_barcode, '')) = '' THEN
    RAISE EXCEPTION 'barcode is required' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_title) < 3 OR char_length(v_title) > 120 THEN
    RAISE EXCEPTION 'topic must be 3-120 characters' USING ERRCODE = '22023';
  END IF;
  IF char_length(v_body) < 10 OR char_length(v_body) > 4000 THEN
    RAISE EXCEPTION 'message must be 10-4000 characters' USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM profiles WHERE id = v_uid) THEN
    RAISE EXCEPTION 'profile missing' USING ERRCODE = '23503';
  END IF;

  INSERT INTO discussions (barcode, challenge_id, title, created_by)
  VALUES (btrim(p_barcode), p_challenge_id, v_title, v_uid)
  RETURNING * INTO v_disc;

  INSERT INTO comments (discussion_id, body, created_by)
  VALUES (v_disc.id, v_body, v_uid)
  RETURNING id INTO v_cid;

  UPDATE discussions SET opening_comment_id = v_cid
   WHERE id = v_disc.id
  RETURNING * INTO v_disc;

  RETURN v_disc;
END;
$$;

REVOKE ALL ON FUNCTION public.start_discussion(text, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_discussion(text, text, text, uuid) TO authenticated;
