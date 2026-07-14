-- Insert a new (empty) dua line at a given position. This is a structural change,
-- so it is restricted to full editors (translation_editors.language_code = '*').
-- The function runs as SECURITY DEFINER and enforces authorization itself, so no
-- INSERT RLS policies are needed on dua_lines / dua_line_texts.
--
-- All following lines are shifted down by one, the new line is inserted, and an
-- empty dua_line_texts row is created for every language the dua already uses,
-- so the new line becomes editable through the normal per-language edit flow.

CREATE OR REPLACE FUNCTION public.insert_dua_line(
  p_dua_slug          TEXT,
  p_after_line_number BIGINT,   -- insert AFTER this line_number; 0 = at the very top
  p_type              TEXT      -- 'SUPPLICATION' or 'INSTRUCTION'
)
  RETURNS BIGINT                -- the new line_number
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
DECLARE
  v_dua_id          BIGINT;
  v_new_line_id     BIGINT;
  v_new_line_number BIGINT;
BEGIN
  -- authz: only full editors may change the structure
  IF NOT EXISTS (
    SELECT 1 FROM translation_editors
    WHERE user_id = auth.uid() AND language_code = '*'
  ) THEN
    RAISE EXCEPTION 'not authorized to insert lines';
  END IF;

  IF p_type NOT IN ('SUPPLICATION', 'INSTRUCTION') THEN
    RAISE EXCEPTION 'invalid line type: %', p_type;
  END IF;

  SELECT id INTO v_dua_id FROM duas WHERE slug = p_dua_slug;
  IF v_dua_id IS NULL THEN
    RAISE EXCEPTION 'dua not found: %', p_dua_slug;
  END IF;

  v_new_line_number := p_after_line_number + 1;

  -- shift subsequent lines down by one
  UPDATE dua_lines
    SET line_number = line_number + 1
    WHERE dua_id = v_dua_id AND line_number >= v_new_line_number;

  -- insert the new empty line
  INSERT INTO dua_lines (dua_id, line_number, type, begin_of_section, repetitions_number)
    VALUES (v_dua_id, v_new_line_number, p_type, false, null)
    RETURNING id INTO v_new_line_id;

  -- create empty text rows for exactly the languages this dua already uses
  INSERT INTO dua_line_texts (dua_line_id, language_code, text)
    SELECT v_new_line_id, x.language_code, ''
    FROM (
      SELECT DISTINCT dlt.language_code
      FROM dua_line_texts dlt
      JOIN dua_lines dl ON dl.id = dlt.dua_line_id
      WHERE dl.dua_id = v_dua_id
    ) x;

  RETURN v_new_line_number;
END;
$$;

GRANT EXECUTE ON FUNCTION public.insert_dua_line(TEXT, BIGINT, TEXT) TO authenticated;
