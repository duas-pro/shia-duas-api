-- Per-user, per-language editing permissions for dua line texts.
--
-- Editors may change the arabic text, transliteration and translations of a
-- dua line directly from the frontend translation view. Who may edit which
-- language is controlled by rows in `translation_editors` (managed manually by
-- the operator via the Supabase dashboard). A row with language_code = '*'
-- grants access to every language.
--
-- `dua_line_texts` already has RLS enabled with a public SELECT policy
-- (see 20250730194125_enable_read_access_for_all_users.sql), so we only add the
-- permission table, an audit column, a stamping trigger and the UPDATE policy.

-- 1) Permission table -------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.translation_editors (
  user_id       UUID        NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  language_code TEXT        NOT NULL, -- 'ar','translit','en','de','fa','tr','ur' or '*' (all)
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, language_code)
);

ALTER TABLE public.translation_editors ENABLE ROW LEVEL SECURITY;

-- Users may read their OWN permissions (needed so the frontend can show the
-- edit UI). Assigning permissions is done via the dashboard / service role,
-- so no insert/update/delete policy is defined for regular users.
CREATE POLICY "Read own editor permissions"
  ON public.translation_editors
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

GRANT SELECT ON TABLE public.translation_editors TO authenticated;
GRANT ALL    ON TABLE public.translation_editors TO service_role;

-- 2) Audit column: who last edited a line text ------------------------------
ALTER TABLE public.dua_line_texts
  ADD COLUMN IF NOT EXISTS updated_by UUID REFERENCES auth.users(id);

-- 3) Stamp updated_at / updated_by on every update (fälschungssicher) --------
CREATE OR REPLACE FUNCTION public.stamp_dua_line_text_update()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
BEGIN
  NEW.updated_at := now();
  NEW.updated_by := auth.uid();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_stamp_dua_line_text ON public.dua_line_texts;
CREATE TRIGGER trg_stamp_dua_line_text
  BEFORE UPDATE ON public.dua_line_texts
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_dua_line_text_update();

-- 4) Allow updates only for permitted languages -----------------------------
ALTER TABLE public.dua_line_texts ENABLE ROW LEVEL SECURITY;

GRANT SELECT, UPDATE ON TABLE public.dua_line_texts TO authenticated;

CREATE POLICY "Edit texts of permitted languages"
  ON public.dua_line_texts
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.translation_editors te
      WHERE te.user_id = auth.uid()
        AND (te.language_code = dua_line_texts.language_code OR te.language_code = '*')
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.translation_editors te
      WHERE te.user_id = auth.uid()
        AND (te.language_code = dua_line_texts.language_code OR te.language_code = '*')
    )
  );

-- 5) Grant permissions (operator runs this manually, examples) ---------------
-- INSERT INTO public.translation_editors (user_id, language_code)
--   VALUES ('<your-uuid>', '*');                       -- all languages
-- INSERT INTO public.translation_editors (user_id, language_code)
--   VALUES ('<user-x-uuid>', 'ur');                    -- Urdu only
-- INSERT INTO public.translation_editors (user_id, language_code)
--   VALUES ('<user-y-uuid>', 'ar'), ('<user-y-uuid>', 'fa');  -- Arabic + Persian
