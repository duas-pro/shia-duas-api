-- Allow editors to edit dua_infos title / description / seo_description for the
-- languages they are permitted for. Per-language, same rule as dua_line_texts
-- (translation_editors.language_code matching or '*').
-- dua_infos already has RLS enabled with a public SELECT policy.

-- audit column
ALTER TABLE public.dua_infos
  ADD COLUMN IF NOT EXISTS updated_by UUID REFERENCES auth.users(id);

-- stamp updated_at / updated_by on every update
CREATE OR REPLACE FUNCTION public.stamp_dua_info_update()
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

DROP TRIGGER IF EXISTS trg_stamp_dua_info ON public.dua_infos;
CREATE TRIGGER trg_stamp_dua_info
  BEFORE UPDATE ON public.dua_infos
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_dua_info_update();

-- authenticated users may update only the editable text columns
GRANT UPDATE (title, description, seo_description) ON public.dua_infos TO authenticated;

-- ...and only for the languages they are permitted for
CREATE POLICY "Edit dua infos of permitted languages"
  ON public.dua_infos
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM translation_editors te
      WHERE te.user_id = auth.uid()
        AND (te.language_code = dua_infos.language_code OR te.language_code = '*')
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM translation_editors te
      WHERE te.user_id = auth.uid()
        AND (te.language_code = dua_infos.language_code OR te.language_code = '*')
    )
  );
