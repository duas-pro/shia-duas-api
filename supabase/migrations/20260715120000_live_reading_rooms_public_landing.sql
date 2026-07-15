-- Turn the live_reading_sessions table into reusable "rooms": a fixed code that a
-- mosque can point at different duas over time. Two changes:
--   1. Drop the NOT NULL on `schedule` — rooms no longer carry a schedule; the
--      column is kept for backwards compatibility but is no longer written by the app.
--   2. Add a SECURITY DEFINER RPC so the public (anonymous) live-reading landing
--      page and printable flyer can look a room up by its code WITHOUT exposing
--      user_id or any other private column, and without a broad SELECT policy.

-- 1. schedule is now optional
ALTER TABLE live_reading_sessions
  ALTER COLUMN schedule DROP NOT NULL;

-- 2. Public read-by-code RPC.
-- Returns only the columns the landing page / flyer need. Runs as SECURITY DEFINER
-- so it bypasses RLS for this narrow, safe projection; codes are printed on posters
-- and are not secret. Uppercases the input so scans/links are case-insensitive.
CREATE OR REPLACE FUNCTION public.get_live_reading_room(p_code TEXT)
  RETURNS TABLE (
    code      TEXT,
    name      TEXT,
    dua_slug  TEXT,
    dua_title JSONB
  )
  LANGUAGE sql
  SECURITY DEFINER
  SET search_path = public
AS $$
  SELECT s.code, s.name, s.dua_slug, s.dua_title
  FROM live_reading_sessions s
  WHERE s.code = UPPER(p_code)
  LIMIT 1;
$$;

GRANT EXECUTE ON FUNCTION public.get_live_reading_room(TEXT) TO anon, authenticated;
