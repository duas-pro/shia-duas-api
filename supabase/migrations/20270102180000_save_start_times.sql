-- Admin: save the start times of one recording in one step. Full editors only.
-- p_times: [{line_id, old, ms}] in milliseconds; null = no start time. "old" is what the editor
-- saw when loading: if it changed since, nothing is saved.
CREATE FUNCTION public.save_start_times(p_recitation_uuid UUID, p_times JSONB, p_reason TEXT DEFAULT NULL)
  RETURNS INT -- changed rows
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_dua_id BIGINT;
  v_line   BIGINT;
  v_ms     BIGINT;
  v_old    BIGINT;
  v_count  INT := 0;
  e        JSONB;
BEGIN
  PERFORM assert_full_editor();
  -- Locked, so that two editors of the same recording wait for each other
  SELECT dua_id INTO v_dua_id FROM dua_recitations WHERE uuid = p_recitation_uuid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown recitation'; END IF;
  PERFORM set_audit_reason(p_reason);

  FOR e IN SELECT * FROM jsonb_array_elements(p_times) LOOP
    v_line := (e ->> 'line_id')::bigint;
    v_ms := (e ->> 'ms')::bigint;
    IF v_ms < 0 THEN RAISE EXCEPTION 'invalid start time'; END IF;
    IF NOT EXISTS (SELECT 1 FROM dua_lines WHERE id = v_line AND dua_id = v_dua_id) THEN
      RAISE EXCEPTION 'unknown line';
    END IF;
    -- No row leaves v_old null
    SELECT start_time_in_ms INTO v_old FROM dua_lines_has_recitations
      WHERE dua_line_id = v_line AND dua_recitation_uuid = p_recitation_uuid;
    IF v_old IS DISTINCT FROM (e ->> 'old')::bigint THEN RAISE EXCEPTION 'conflict'; END IF;
    CONTINUE WHEN v_ms IS NOT DISTINCT FROM v_old;

    IF v_ms IS NULL THEN
      DELETE FROM dua_lines_has_recitations
        WHERE dua_line_id = v_line AND dua_recitation_uuid = p_recitation_uuid;
    ELSIF v_old IS NULL THEN
      INSERT INTO dua_lines_has_recitations (dua_line_id, dua_recitation_uuid, start_time_in_ms)
        VALUES (v_line, p_recitation_uuid, v_ms);
    ELSE
      UPDATE dua_lines_has_recitations SET start_time_in_ms = v_ms
        WHERE dua_line_id = v_line AND dua_recitation_uuid = p_recitation_uuid;
    END IF;
    v_count := v_count + 1;
  END LOOP;
  RETURN v_count;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.save_start_times(UUID, JSONB, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_start_times(UUID, JSONB, TEXT) TO authenticated;
