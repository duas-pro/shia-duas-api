-- Live reading independent of a dua: the host changes the dua while reading, everyone follows.
--
-- Until now the channel was public and everyone knowing the code could act as host. Now the host
-- calls set_live_state(), which checks the owner, stores the state (late arrivals read it from the
-- room) and sends it to the private channel "room:CODE". Participants can only listen and be counted.
--
-- The old frontend keeps using its public channel "CODE" until the switch; it does not touch any of this.

ALTER TABLE public.live_reading_sessions
  ALTER COLUMN dua_slug DROP NOT NULL, -- a new room has no dua yet
  ADD COLUMN current_verse INT NOT NULL DEFAULT 0,    -- index, 0 = first verse
  ADD COLUMN live_at       TIMESTAMPTZ,               -- last sign of life from the host, null = ended
  ADD COLUMN program       TEXT[] NOT NULL DEFAULT '{}'; -- slugs in the order of the evening

-- Hosts repeat their state every 30 seconds
CREATE FUNCTION public.is_room_live(p_live_at TIMESTAMPTZ)
  RETURNS BOOLEAN LANGUAGE sql STABLE
AS $$ SELECT coalesce(p_live_at > now() - interval '90 seconds', false) $$;

DROP FUNCTION public.get_live_reading_room(TEXT); -- the return type changes, same first columns
CREATE FUNCTION public.get_live_reading_room(p_code TEXT)
  RETURNS TABLE (
    code TEXT, name TEXT, dua_slug TEXT, dua_title JSONB, current_verse INT, is_live BOOLEAN, program TEXT[]
  )
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path = public
AS $$
  SELECT s.code, s.name, s.dua_slug, s.dua_title, s.current_verse, is_room_live(s.live_at), s.program
  FROM live_reading_sessions s
  WHERE s.code = upper(p_code)
  LIMIT 1;
$$;
GRANT EXECUTE ON FUNCTION public.get_live_reading_room(TEXT) TO anon, authenticated;

CREATE FUNCTION public.set_live_state(p_code TEXT, p_dua_slug TEXT, p_verse INT)
  RETURNS VOID
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
DECLARE
  v_code  TEXT := upper(p_code);
  v_title JSONB;
BEGIN
  SELECT coalesce(jsonb_object_agg(i.language_code, i.title) FILTER (WHERE i.title IS NOT NULL), '{}')
    INTO v_title
  FROM duas d LEFT JOIN dua_infos i ON i.dua_id = d.id
  WHERE d.slug = p_dua_slug
  GROUP BY d.id;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown dua'; END IF;

  UPDATE live_reading_sessions
    SET dua_slug = p_dua_slug, dua_title = v_title, current_verse = greatest(p_verse, 0), live_at = now()
    WHERE code = v_code AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'not the owner of this room'; END IF;

  PERFORM realtime.send(
    jsonb_build_object('dua_slug', p_dua_slug, 'verse', greatest(p_verse, 0)), 'state', 'room:' || v_code, true
  );
END;
$$;
REVOKE EXECUTE ON FUNCTION public.set_live_state(TEXT, TEXT, INT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_live_state(TEXT, TEXT, INT) TO authenticated;

CREATE FUNCTION public.end_live(p_code TEXT)
  RETURNS VOID
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
BEGIN
  UPDATE live_reading_sessions SET live_at = NULL WHERE code = upper(p_code) AND user_id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'not the owner of this room'; END IF;
  PERFORM realtime.send('{}'::jsonb, 'ended', 'room:' || upper(p_code), true);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.end_live(TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.end_live(TEXT) TO authenticated;

-- Everyone may listen and be counted (presence); nobody may broadcast, that is set_live_state()
CREATE POLICY "Listen to live rooms"
  ON realtime.messages FOR SELECT TO anon, authenticated
  USING (realtime.topic() LIKE 'room:%' AND extension IN ('broadcast', 'presence'));
CREATE POLICY "Be counted in live rooms"
  ON realtime.messages FOR INSERT TO anon, authenticated
  WITH CHECK (realtime.topic() LIKE 'room:%' AND extension = 'presence');
