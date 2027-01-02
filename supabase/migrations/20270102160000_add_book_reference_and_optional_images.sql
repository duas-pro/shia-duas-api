-- dua_references holds the page a dua was taken from. Add the book behind it, if known
-- (e.g. "Mafatih al-Jinan").
ALTER TABLE public.dua_references
  ADD COLUMN book_reference TEXT;

-- New duas may be published without an image.
ALTER TABLE public.duas
  ALTER COLUMN background_image_low_quality_url DROP NOT NULL,
  ALTER COLUMN background_image_high_quality_url DROP NOT NULL;
