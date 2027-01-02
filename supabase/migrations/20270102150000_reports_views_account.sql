-- Visitors: report a mistake, count views, delete the own account.

-- 1) Reports --------------------------------------------------------------------
-- The line id stays right when lines are inserted or moved; line_number is what the visitor saw.
ALTER TABLE public.error_reports
  ADD COLUMN dua_line_id BIGINT REFERENCES public.dua_lines(id) ON DELETE SET NULL,
  ADD COLUMN status      TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'done', 'rejected')),
  ADD COLUMN resolved_at TIMESTAMPTZ,
  ADD COLUMN resolved_by UUID;

CREATE INDEX error_reports_status_idx ON public.error_reports (status, created_at DESC);

-- Reports contain e-mail addresses: no direct access, only through the functions
DROP POLICY IF EXISTS "Enable insert for all users" ON public.error_reports;
REVOKE ALL ON TABLE public.error_reports FROM anon, authenticated;

CREATE FUNCTION public.report_error(
  p_dua_slug TEXT, p_line_id BIGINT, p_language_code TEXT, p_text TEXT, p_email TEXT DEFAULT NULL
)
  RETURNS VOID
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
DECLARE
  v_line_number BIGINT;
BEGIN
  IF length(trim(coalesce(p_text, ''))) NOT BETWEEN 3 AND 2000 THEN RAISE EXCEPTION 'invalid text'; END IF;
  IF length(p_email) > 200 THEN RAISE EXCEPTION 'invalid email'; END IF;
  IF NOT EXISTS (SELECT 1 FROM duas WHERE slug = p_dua_slug) THEN RAISE EXCEPTION 'unknown dua'; END IF;
  IF NOT EXISTS (SELECT 1 FROM languages WHERE code = p_language_code) THEN RAISE EXCEPTION 'unknown language'; END IF;
  -- Brake for spam; real visitors stay far below
  IF (SELECT count(*) FROM error_reports WHERE created_at > now() - interval '1 hour') >= 60 THEN
    RAISE EXCEPTION 'too many reports';
  END IF;
  SELECT dl.line_number INTO v_line_number
  FROM dua_lines dl JOIN duas d ON d.id = dl.dua_id
  WHERE dl.id = p_line_id AND d.slug = p_dua_slug;

  INSERT INTO error_reports (dua_slug, dua_line_id, line_number, language_code, error_description, user_email)
  VALUES (p_dua_slug, CASE WHEN v_line_number IS NOT NULL THEN p_line_id END, v_line_number::text,
          p_language_code, trim(p_text), nullif(trim(p_email), ''));
END;
$$;
REVOKE EXECUTE ON FUNCTION public.report_error(TEXT, BIGINT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.report_error(TEXT, BIGINT, TEXT, TEXT, TEXT) TO anon, authenticated;

-- 2) Views, the basis of "Oft gelesen". Nothing has counted them since the API was rebuilt. -----
CREATE FUNCTION public.count_dua_view(p_dua_slug TEXT)
  RETURNS VOID
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public
AS $$
  UPDATE duas SET page_views = page_views + 1 WHERE slug = p_dua_slug;
$$;
REVOKE EXECUTE ON FUNCTION public.count_dua_view(TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.count_dua_view(TEXT) TO anon, authenticated;

-- 3) Delete the own account, rooms included (ON DELETE CASCADE). Editors are referenced by
--    their changes (updated_by) and have to ask.
CREATE FUNCTION public.delete_own_account()
  RETURNS VOID
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not signed in'; END IF;
  IF EXISTS (SELECT 1 FROM translation_editors WHERE user_id = auth.uid()) THEN
    RAISE EXCEPTION 'editors cannot delete their account';
  END IF;
  DELETE FROM auth.users WHERE id = auth.uid();
END;
$$;
REVOKE EXECUTE ON FUNCTION public.delete_own_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_own_account() TO authenticated;
