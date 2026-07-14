-- Allow full editors to toggle dua_lines.begin_of_section (marks a section break
-- in the reading view). begin_of_section is not language-specific, so it is
-- restricted to full editors (translation_editors.language_code = '*'),
-- consistent with inserting lines.

-- audit column
ALTER TABLE public.dua_lines
  ADD COLUMN IF NOT EXISTS updated_by UUID REFERENCES auth.users(id);

-- stamp updated_at / updated_by on every update
CREATE OR REPLACE FUNCTION public.stamp_dua_line_update()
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

DROP TRIGGER IF EXISTS trg_stamp_dua_line ON public.dua_lines;
CREATE TRIGGER trg_stamp_dua_line
  BEFORE UPDATE ON public.dua_lines
  FOR EACH ROW
  EXECUTE FUNCTION public.stamp_dua_line_update();

-- authenticated users may update ONLY the begin_of_section column (not
-- line_number/type/etc.); structural inserts go through the SECURITY DEFINER
-- RPC which bypasses this grant.
GRANT UPDATE (begin_of_section) ON public.dua_lines TO authenticated;

-- ...and only if they are full editors
CREATE POLICY "Edit section flag (full editors)"
  ON public.dua_lines
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM translation_editors te
      WHERE te.user_id = auth.uid() AND te.language_code = '*'
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM translation_editors te
      WHERE te.user_id = auth.uid() AND te.language_code = '*'
    )
  );
