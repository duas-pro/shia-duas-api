-- Admin: edit a whole dua in one step, structure, reports, invitations and history.
-- Rights stay in translation_editors: one row per language, '*' = everything ("full editor").

CREATE FUNCTION public.can_edit(p_language_code TEXT)
  RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM translation_editors WHERE user_id = auth.uid() AND language_code IN (p_language_code, '*')
  );
$$;

CREATE FUNCTION public.assert_full_editor()
  RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$ BEGIN IF NOT can_edit('*') THEN RAISE EXCEPTION 'not allowed'; END IF; END; $$;

CREATE FUNCTION public.assert_editor()
  RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM translation_editors WHERE user_id = auth.uid()) THEN RAISE EXCEPTION 'not allowed'; END IF;
END;
$$;

-- The reason of a change, read by audit_row()
CREATE FUNCTION public.set_audit_reason(p_reason TEXT)
  RETURNS VOID LANGUAGE sql SET search_path = public
AS $$ SELECT set_config('audit.actor', jsonb_build_object('reason', p_reason)::text, true); $$;

-- 1) Save ---------------------------------------------------------------------------
-- p_texts: [{line_id, language_code, old, text}]
-- p_infos: [{language_code, old: {…}, title, description, seo_description}]
-- p_lines: [{id, type, begin_of_section, repetitions_number}]   full editors
-- p_meta:  {narrator, tags}                                     full editors
-- "old" is the text the editor started from: if somebody else changed it meanwhile, nothing is saved.
CREATE FUNCTION public.save_dua(
  p_dua_slug TEXT, p_texts JSONB DEFAULT '[]', p_infos JSONB DEFAULT '[]', p_lines JSONB DEFAULT '[]',
  p_meta JSONB DEFAULT NULL, p_reason TEXT DEFAULT NULL
)
  RETURNS INT -- changed rows
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_dua_id BIGINT;
  v_old    TEXT;
  v_info   dua_infos;
  v_count  INT := 0;
  e        JSONB;
  v_lang   TEXT;
BEGIN
  PERFORM assert_editor();
  SELECT id INTO v_dua_id FROM duas WHERE slug = p_dua_slug;
  IF v_dua_id IS NULL THEN RAISE EXCEPTION 'unknown dua'; END IF;
  PERFORM set_audit_reason(p_reason);

  FOR e IN SELECT * FROM jsonb_array_elements(p_texts) LOOP
    v_lang := e ->> 'language_code';
    IF NOT can_edit(v_lang) THEN RAISE EXCEPTION 'not allowed: %', v_lang; END IF;
    IF NOT EXISTS (SELECT 1 FROM dua_lines WHERE id = (e ->> 'line_id')::bigint AND dua_id = v_dua_id) THEN
      RAISE EXCEPTION 'unknown line';
    END IF;
    SELECT text INTO v_old FROM dua_line_texts
      WHERE dua_line_id = (e ->> 'line_id')::bigint AND language_code = v_lang FOR UPDATE;
    IF NOT FOUND THEN
      INSERT INTO dua_line_texts (dua_line_id, language_code, text)
        VALUES ((e ->> 'line_id')::bigint, v_lang, e ->> 'text');
    ELSIF coalesce(v_old, '') <> coalesce(e ->> 'old', '') THEN
      RAISE EXCEPTION 'conflict';
    ELSE
      UPDATE dua_line_texts SET text = e ->> 'text'
        WHERE dua_line_id = (e ->> 'line_id')::bigint AND language_code = v_lang;
    END IF;
    v_count := v_count + 1;
  END LOOP;

  FOR e IN SELECT * FROM jsonb_array_elements(p_infos) LOOP
    v_lang := e ->> 'language_code';
    IF NOT can_edit(v_lang) THEN RAISE EXCEPTION 'not allowed: %', v_lang; END IF;
    SELECT * INTO v_info FROM dua_infos WHERE dua_id = v_dua_id AND language_code = v_lang FOR UPDATE;
    IF NOT FOUND THEN
      INSERT INTO dua_infos (dua_id, language_code, title, description, seo_description)
        VALUES (v_dua_id, v_lang, e ->> 'title', nullif(e ->> 'description', ''), nullif(e ->> 'seo_description', ''));
    ELSIF coalesce(v_info.title, '') <> coalesce(e #>> '{old,title}', '')
       OR coalesce(v_info.description, '') <> coalesce(e #>> '{old,description}', '')
       OR coalesce(v_info.seo_description, '') <> coalesce(e #>> '{old,seo_description}', '') THEN
      RAISE EXCEPTION 'conflict';
    ELSE
      UPDATE dua_infos
        SET title = e ->> 'title', description = nullif(e ->> 'description', ''),
            seo_description = nullif(e ->> 'seo_description', '')
        WHERE id = v_info.id;
    END IF;
    v_count := v_count + 1;
  END LOOP;

  IF jsonb_array_length(p_lines) > 0 OR p_meta IS NOT NULL THEN PERFORM assert_full_editor(); END IF;

  FOR e IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    IF e ->> 'type' NOT IN ('SUPPLICATION', 'INSTRUCTION') THEN RAISE EXCEPTION 'invalid line type'; END IF;
    UPDATE dua_lines
      SET type = e ->> 'type', begin_of_section = (e ->> 'begin_of_section')::boolean,
          repetitions_number = (e ->> 'repetitions_number')::int
      WHERE id = (e ->> 'id')::bigint AND dua_id = v_dua_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'unknown line'; END IF;
    v_count := v_count + 1;
  END LOOP;

  IF p_meta IS NOT NULL THEN
    UPDATE duas
      SET narrator = nullif(p_meta ->> 'narrator', ''),
          tags = ARRAY(SELECT jsonb_array_elements_text(coalesce(p_meta -> 'tags', '[]')))
      WHERE id = v_dua_id;
    v_count := v_count + 1;
  END IF;
  RETURN v_count;
END;
$$;

-- 2) Structure. Inserting already exists: insert_dua_line() ---------------------------
CREATE FUNCTION public.delete_dua_line(p_line_id BIGINT, p_reason TEXT DEFAULT NULL)
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_line dua_lines;
BEGIN
  PERFORM assert_full_editor();
  PERFORM set_audit_reason(p_reason);
  SELECT * INTO v_line FROM dua_lines WHERE id = p_line_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'unknown line'; END IF;
  DELETE FROM dua_lines_has_recitations WHERE dua_line_id = p_line_id;
  DELETE FROM dua_line_texts WHERE dua_line_id = p_line_id;
  DELETE FROM dua_lines WHERE id = p_line_id;
  UPDATE dua_lines SET line_number = line_number - 1
    WHERE dua_id = v_line.dua_id AND line_number > v_line.line_number;
END;
$$;

-- Swaps a line with its neighbour (-1 = up, 1 = down); start times stay with the position
CREATE FUNCTION public.move_dua_line(p_line_id BIGINT, p_direction INT)
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_line  dua_lines;
  v_other dua_lines;
BEGIN
  PERFORM assert_full_editor();
  IF p_direction NOT IN (-1, 1) THEN RAISE EXCEPTION 'invalid direction'; END IF;
  SELECT * INTO v_line FROM dua_lines WHERE id = p_line_id;
  SELECT * INTO v_other FROM dua_lines
    WHERE dua_id = v_line.dua_id AND line_number = v_line.line_number + p_direction;
  IF v_other.id IS NULL THEN RAISE EXCEPTION 'no neighbour'; END IF;

  UPDATE dua_lines
    SET line_number = CASE id WHEN v_line.id THEN v_other.line_number ELSE v_line.line_number END
    WHERE id IN (v_line.id, v_other.id);

  WITH swapped AS (
    SELECT r.id,
      (SELECT o.start_time_in_ms FROM dua_lines_has_recitations o
        WHERE o.dua_recitation_uuid = r.dua_recitation_uuid
          AND o.dua_line_id = CASE r.dua_line_id WHEN v_line.id THEN v_other.id ELSE v_line.id END) AS ms
    FROM dua_lines_has_recitations r
    WHERE r.dua_line_id IN (v_line.id, v_other.id)
  )
  UPDATE dua_lines_has_recitations r SET start_time_in_ms = s.ms
    FROM swapped s WHERE s.id = r.id AND s.ms IS NOT NULL;
END;
$$;

-- 3) Overview --------------------------------------------------------------------------
CREATE FUNCTION public.admin_overview()
  RETURNS TABLE (
    slug TEXT, type TEXT, titles JSONB, lines INT,
    missing JSONB,        -- {language: number of lines without text}
    descriptions TEXT[],  -- languages with a description
    recitations INT, missing_times INT, tags INT, open_reports INT
  )
  LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_editor();
  RETURN QUERY
  WITH codes AS (SELECT unnest(ARRAY['ar', 'translit', 'de', 'en', 'fa', 'tr', 'ur']) AS code),
  counts AS (SELECT dl.dua_id, count(*)::int AS n FROM dua_lines dl GROUP BY dl.dua_id),
  -- An instruction needs no transliteration
  texts AS (
    SELECT dl.dua_id, c.code,
      count(*) FILTER (WHERE coalesce(trim(t.text), '') = '' AND NOT (c.code = 'translit' AND dl.type = 'INSTRUCTION'))::int AS gaps
    FROM dua_lines dl CROSS JOIN codes c
    LEFT JOIN dua_line_texts t ON t.dua_line_id = dl.id AND t.language_code = c.code
    GROUP BY dl.dua_id, c.code
  )
  SELECT d.slug::text, d.type::text,
    (SELECT jsonb_object_agg(i.language_code, i.title) FROM dua_infos i
      WHERE i.dua_id = d.id AND i.language_code IN ('translit', 'de', 'ar')),
    coalesce(c.n, 0),
    (SELECT coalesce(jsonb_object_agg(x.code, x.gaps) FILTER (WHERE x.gaps > 0), '{}') FROM texts x WHERE x.dua_id = d.id),
    ARRAY(SELECT i.language_code::text FROM dua_infos i WHERE i.dua_id = d.id AND coalesce(i.description, '') <> ''),
    (SELECT count(*)::int FROM dua_recitations r WHERE r.dua_id = d.id),
    (SELECT coalesce(sum(greatest(coalesce(c.n, 0) -
        (SELECT count(*) FROM dua_lines_has_recitations h WHERE h.dua_recitation_uuid = r.uuid), 0)), 0)::int
      FROM dua_recitations r WHERE r.dua_id = d.id),
    coalesce(cardinality(d.tags), 0),
    (SELECT count(*)::int FROM error_reports e WHERE e.dua_slug = d.slug AND e.status = 'open' AND can_edit(e.language_code))
  FROM duas d LEFT JOIN counts c ON c.dua_id = d.id
  ORDER BY d.slug;
END;
$$;

-- 4) Reports ----------------------------------------------------------------------------
-- Editors see their languages; the sender's address only full editors
CREATE FUNCTION public.list_reports(p_status TEXT DEFAULT 'open')
  RETURNS TABLE (
    id BIGINT, created_at TIMESTAMPTZ, dua_slug TEXT, dua_line_id BIGINT, line_number BIGINT,
    language_code TEXT, error_description TEXT, user_email TEXT, status TEXT, dua_title TEXT
  )
  LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_editor();
  RETURN QUERY
  SELECT e.id, e.created_at, e.dua_slug, e.dua_line_id,
    coalesce(dl.line_number, nullif(regexp_replace(e.line_number, '\D', '', 'g'), '')::bigint)::bigint,
    e.language_code, e.error_description, CASE WHEN can_edit('*') THEN e.user_email END, e.status,
    (SELECT i.title::text FROM dua_infos i JOIN duas d ON d.id = i.dua_id
      WHERE d.slug = e.dua_slug AND i.language_code = 'translit')
  FROM error_reports e LEFT JOIN dua_lines dl ON dl.id = e.dua_line_id
  WHERE e.status = p_status AND can_edit(e.language_code)
  ORDER BY e.created_at DESC
  LIMIT 200;
END;
$$;

CREATE FUNCTION public.resolve_report(p_id BIGINT, p_status TEXT)
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  UPDATE error_reports
    SET status = p_status, updated_at = now(),
        resolved_at = CASE WHEN p_status <> 'open' THEN now() END,
        resolved_by = CASE WHEN p_status <> 'open' THEN auth.uid() END
    WHERE id = p_id AND can_edit(language_code);
  IF NOT FOUND THEN RAISE EXCEPTION 'not allowed'; END IF;
END;
$$;

-- 5) Editors and invitations --------------------------------------------------------------
-- An invitation is a secret link, not an address: new accounts are confirmed without proof
-- (mailer_autoconfirm), so an address alone proves nothing.
CREATE TABLE public.editor_invitations (
  token          UUID        PRIMARY KEY DEFAULT gen_random_uuid(),
  label          TEXT        NOT NULL, -- for whom
  language_codes TEXT[]      NOT NULL CHECK (cardinality(language_codes) > 0),
  invited_by     UUID        NOT NULL,
  created_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at     TIMESTAMPTZ NOT NULL DEFAULT now() + interval '14 days'
);
ALTER TABLE public.editor_invitations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.editor_invitations FROM anon, authenticated;

CREATE FUNCTION public.assert_language_codes(p_codes TEXT[])
  RETURNS VOID LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM unnest(p_codes) c WHERE c <> '*' AND NOT EXISTS (SELECT 1 FROM languages l WHERE l.code = c)) THEN
    RAISE EXCEPTION 'unknown language';
  END IF;
END;
$$;

CREATE FUNCTION public.invite_editor(p_label TEXT, p_language_codes TEXT[])
  RETURNS UUID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_token UUID;
BEGIN
  PERFORM assert_full_editor();
  PERFORM assert_language_codes(p_language_codes);
  INSERT INTO editor_invitations (label, language_codes, invited_by)
    VALUES (left(trim(p_label), 200), p_language_codes, auth.uid()) RETURNING token INTO v_token;
  RETURN v_token;
END;
$$;

CREATE FUNCTION public.accept_editor_invitation(p_token UUID)
  RETURNS TEXT[]
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_codes TEXT[];
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not signed in'; END IF;
  DELETE FROM editor_invitations WHERE token = p_token AND expires_at > now() RETURNING language_codes INTO v_codes;
  IF v_codes IS NULL THEN RAISE EXCEPTION 'invitation not valid'; END IF;
  INSERT INTO translation_editors (user_id, language_code) SELECT auth.uid(), unnest(v_codes) ON CONFLICT DO NOTHING;
  RETURN v_codes;
END;
$$;

CREATE FUNCTION public.list_editors()
  RETURNS TABLE (user_id UUID, token UUID, label TEXT, language_codes TEXT[], expires_at TIMESTAMPTZ)
  LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_full_editor();
  RETURN QUERY
  SELECT te.user_id, NULL::uuid, u.email::text, array_agg(te.language_code ORDER BY te.language_code), NULL::timestamptz
    FROM translation_editors te JOIN auth.users u ON u.id = te.user_id GROUP BY te.user_id, u.email
  UNION ALL
  SELECT NULL::uuid, i.token, i.label, i.language_codes, i.expires_at FROM editor_invitations i WHERE i.expires_at > now();
END;
$$;

-- An empty list takes all rights away
CREATE FUNCTION public.set_editor_languages(p_user_id UUID, p_language_codes TEXT[])
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_full_editor();
  PERFORM assert_language_codes(p_language_codes);
  IF p_user_id = auth.uid() AND NOT '*' = ANY (p_language_codes) THEN
    RAISE EXCEPTION 'you cannot lock yourself out';
  END IF;
  DELETE FROM translation_editors WHERE user_id = p_user_id AND language_code <> ALL (p_language_codes);
  INSERT INTO translation_editors (user_id, language_code) SELECT p_user_id, unnest(p_language_codes) ON CONFLICT DO NOTHING;
END;
$$;

CREATE FUNCTION public.revoke_editor_invitation(p_token UUID)
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_full_editor();
  DELETE FROM editor_invitations WHERE token = p_token;
END;
$$;

-- 6) History --------------------------------------------------------------------------------
-- One entry per saving (tx_id), at most 100 changes each. Editors see their languages.
CREATE FUNCTION public.list_history(p_dua_slug TEXT DEFAULT NULL, p_before BIGINT DEFAULT NULL, p_limit INT DEFAULT 30)
  RETURNS TABLE (
    tx_id BIGINT, last_id BIGINT, at TIMESTAMPTZ, actor TEXT, reason TEXT, dua_slug TEXT, dua_title TEXT,
    total INT, changes JSONB
  )
  LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
BEGIN
  PERFORM assert_editor();
  RETURN QUERY
  WITH visible AS (
    SELECT a.*, row_number() OVER (PARTITION BY a.tx_id ORDER BY a.id) AS nr
    FROM audit_log a
    WHERE (p_dua_slug IS NULL OR a.dua_id = (SELECT d.id FROM duas d WHERE d.slug = p_dua_slug))
      AND (can_edit('*') OR (a.table_name <> 'translation_editors' AND a.language_code IS NOT NULL AND can_edit(a.language_code)))
  ), grouped AS (
    SELECT v.tx_id, max(v.id) AS last_id, max(v.at) AS at, min(v.actor_kind) AS kind, (array_agg(v.actor_id))[1] AS actor_id,
      max(v.actor_label) AS label, max(v.reason) AS reason, max(v.dua_id) AS dua_id, count(*)::int AS total,
      jsonb_agg(jsonb_build_object(
        'id', v.id, 'table', v.table_name, 'language', v.language_code, 'action', v.action, 'changes', v.changes,
        'line', (SELECT dl.line_number FROM dua_line_texts t JOIN dua_lines dl ON dl.id = t.dua_line_id
                 WHERE v.table_name = 'dua_line_texts' AND t.id::text = v.row_key)
      ) ORDER BY v.id) FILTER (WHERE v.nr <= 100) AS changes
    FROM visible v
    GROUP BY v.tx_id
  )
  SELECT g.tx_id, g.last_id, g.at,
    CASE WHEN g.kind = 'editor' THEN coalesce((SELECT split_part(u.email, '@', 1) FROM auth.users u WHERE u.id = g.actor_id), 'editor')
         ELSE coalesce(g.label, g.kind) END,
    g.reason, d.slug::text,
    (SELECT i.title::text FROM dua_infos i WHERE i.dua_id = d.id AND i.language_code = 'translit'),
    g.total, g.changes
  FROM grouped g LEFT JOIN duas d ON d.id = g.dua_id
  WHERE p_before IS NULL OR g.last_id < p_before
  ORDER BY g.last_id DESC
  LIMIT least(p_limit, 100);
END;
$$;

-- Brings back the old wording of a text or title, if nobody changed it again since
CREATE FUNCTION public.restore_change(p_audit_id BIGINT)
  RETURNS VOID
  LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  a       audit_log;
  v_row   JSONB;
  v_field TEXT;
BEGIN
  SELECT * INTO a FROM audit_log WHERE id = p_audit_id;
  IF a.id IS NULL OR a.action <> 'update' OR a.table_name NOT IN ('dua_line_texts', 'dua_infos') THEN
    RAISE EXCEPTION 'cannot be restored';
  END IF;
  IF NOT can_edit(a.language_code) THEN RAISE EXCEPTION 'not allowed'; END IF;
  PERFORM set_audit_reason('Alte Fassung wiederhergestellt');

  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE id = $1 FOR UPDATE', a.table_name) INTO v_row USING a.row_key::bigint;
  IF v_row IS NULL THEN RAISE EXCEPTION 'conflict'; END IF;
  FOR v_field IN SELECT jsonb_object_keys(a.changes) LOOP
    IF v_field NOT IN ('text', 'section_title', 'title', 'description', 'seo_description') THEN
      RAISE EXCEPTION 'cannot be restored';
    END IF;
    IF (v_row -> v_field) IS DISTINCT FROM (a.changes -> v_field -> 1) THEN RAISE EXCEPTION 'conflict'; END IF;
    EXECUTE format('UPDATE public.%I SET %I = $1 WHERE id = $2', a.table_name, v_field)
      USING a.changes -> v_field ->> 0, a.row_key::bigint;
  END LOOP;
END;
$$;

-- Only signed-in users may call any of this; each function checks the rights itself
DO $$
DECLARE
  f REGPROCEDURE;
BEGIN
  FOR f IN
    SELECT p.oid::regprocedure FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace AND p.proname IN (
      'can_edit', 'assert_full_editor', 'assert_editor', 'set_audit_reason', 'save_dua', 'delete_dua_line', 'move_dua_line',
      'admin_overview', 'list_reports', 'resolve_report', 'assert_language_codes', 'invite_editor', 'accept_editor_invitation',
      'list_editors', 'set_editor_languages', 'revoke_editor_invitation', 'list_history', 'restore_change'
    )
  LOOP
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END;
$$;
