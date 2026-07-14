-- Set the audio sync start time (start_time_in_ms) of a verse for a recitation.
-- Upserts into dua_lines_has_recitations (there is no unique constraint on
-- (dua_line_id, dua_recitation_uuid), so we update and insert if missing).
-- Restricted to full editors (translation_editors.language_code = '*'); runs as
-- SECURITY DEFINER and enforces authorization itself.

CREATE OR REPLACE FUNCTION public.set_line_start_time(
  p_line_id         BIGINT,
  p_recitation_uuid UUID,
  p_ms              BIGINT
)
  RETURNS VOID
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM translation_editors
    WHERE user_id = auth.uid() AND language_code = '*'
  ) THEN
    RAISE EXCEPTION 'not authorized to edit start times';
  END IF;

  IF p_ms IS NULL OR p_ms < 0 THEN
    RAISE EXCEPTION 'invalid start time: %', p_ms;
  END IF;

  UPDATE dua_lines_has_recitations
    SET start_time_in_ms = p_ms, updated_at = now()
    WHERE dua_line_id = p_line_id AND dua_recitation_uuid = p_recitation_uuid;

  IF NOT FOUND THEN
    INSERT INTO dua_lines_has_recitations (dua_line_id, dua_recitation_uuid, start_time_in_ms)
      VALUES (p_line_id, p_recitation_uuid, p_ms);
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.set_line_start_time(BIGINT, UUID, BIGINT) TO authenticated;
