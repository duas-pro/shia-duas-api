-- Prevent duplicate translations, line numbers and start times. Checked before
-- adding: production has no duplicates in these tables (2027-01-02).

-- One title/description per dua and language. Replaces the plain index on the same columns.
ALTER TABLE public.dua_infos
  ADD CONSTRAINT dua_infos_dua_id_language_code_key UNIQUE (dua_id, language_code);
DROP INDEX IF EXISTS public.idx_dua_infos_dua_id_language_code;

-- One text per line and language. Replaces the plain index on the same columns.
ALTER TABLE public.dua_line_texts
  ADD CONSTRAINT dua_line_texts_dua_line_id_language_code_key UNIQUE (dua_line_id, language_code);
DROP INDEX IF EXISTS public.idx_dua_line_texts_dua_line_id_language_code;

-- One line per position. DEFERRABLE so that it is checked at the end of the statement:
-- insert_dua_line() shifts all following lines with a single UPDATE, which would
-- otherwise collide with the next line halfway through.
ALTER TABLE public.dua_lines
  ADD CONSTRAINT dua_lines_dua_id_line_number_key UNIQUE (dua_id, line_number)
  DEFERRABLE INITIALLY IMMEDIATE;
DROP INDEX IF EXISTS public.idx_dua_lines_dua_id;

-- One start time per line and recitation.
ALTER TABLE public.dua_lines_has_recitations
  ADD CONSTRAINT dua_lines_has_recitations_line_recitation_key UNIQUE (dua_line_id, dua_recitation_uuid);

-- One title/description per collection and language.
ALTER TABLE public.collection_translations
  ADD CONSTRAINT collection_translations_collection_id_language_code_key UNIQUE (collection_id, language_code);
DROP INDEX IF EXISTS public.idx_collection_translations_collection_id;
