-- Change log for all content: who changed what, when and (optionally) why.
-- Same idea as GoMosque's audit_log, adapted to writes through the Supabase API.
--
-- Who:  signed-in user      -> 'editor' + actor_id, always taken from the login
--       service role        -> 'claude' or 'script', as named in the x-audit header
--       anything else       -> 'unknown' (SQL editor, migrations), unless audit.actor is set
-- Why:  "reason" from the x-audit header (base64 of UTF-8 JSON {kind,label,reason,ref}) or,
--       inside SQL functions: select set_config('audit.actor', '{"reason":"…"}', true)
--
-- Not logged: counters (page_views, api_calls, audio_plays), error_reports and
-- live_reading_sessions (personal data of visitors, not content), posts (to be removed).

CREATE TABLE public.audit_log (
  id            BIGINT      GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  at            TIMESTAMPTZ NOT NULL DEFAULT now(),
  tx_id         BIGINT      NOT NULL DEFAULT txid_current(), -- groups everything saved together
  actor_kind    TEXT        NOT NULL,
  actor_id      UUID,       -- no foreign key: the log outlives the account
  actor_label   TEXT,
  reason        TEXT,
  ref           TEXT,
  table_name    TEXT        NOT NULL,
  row_key       TEXT,
  dua_id        BIGINT,     -- for "history of this dua"; no foreign key, see actor_id
  language_code TEXT,
  action        TEXT        NOT NULL,
  changes       JSONB       NOT NULL -- update: {column: [old, new]}, insert/delete: the row
);

CREATE INDEX audit_log_at_idx  ON public.audit_log (at DESC);
CREATE INDEX audit_log_dua_idx ON public.audit_log (dua_id, at DESC);
CREATE INDEX audit_log_row_idx ON public.audit_log (table_name, row_key, at DESC);

-- Append-only: written by the trigger alone, readable for full editors
ALTER TABLE public.audit_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.audit_log FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON TABLE public.audit_log TO authenticated, service_role;

CREATE POLICY "Full editors read the change log"
  ON public.audit_log
  FOR SELECT
  TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.translation_editors te
      WHERE te.user_id = auth.uid() AND te.language_code = '*'
    )
  );

CREATE FUNCTION public.audit_row()
  RETURNS TRIGGER
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path = public
AS $$
DECLARE
  c_ignored CONSTANT TEXT[] := ARRAY['created_at', 'updated_at', 'updated_by', 'page_views', 'api_calls', 'audio_plays'];
  o        JSONB;
  n        JSONB;
  r        JSONB;
  v_diff   JSONB;
  ctx      JSONB;
  v_header TEXT;
  v_uid    UUID := auth.uid();
  v_role   TEXT := nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role';
  v_kind   TEXT;
  v_dua_id BIGINT;
BEGIN
  IF TG_OP <> 'INSERT' THEN o := to_jsonb(OLD) - c_ignored; END IF;
  IF TG_OP <> 'DELETE' THEN n := to_jsonb(NEW) - c_ignored; END IF;
  r := coalesce(n, o);

  IF TG_OP = 'UPDATE' THEN
    SELECT jsonb_object_agg(e.key, jsonb_build_array(o -> e.key, e.value)) INTO v_diff
    FROM jsonb_each(n) e
    WHERE (o -> e.key) IS DISTINCT FROM e.value;
    IF v_diff IS NULL THEN RETURN NULL; END IF;
  ELSE
    v_diff := jsonb_strip_nulls(r);
  END IF;

  ctx := nullif(current_setting('audit.actor', true), '')::jsonb;
  IF ctx IS NULL THEN
    v_header := nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-audit';
    IF v_header IS NOT NULL THEN
      BEGIN
        ctx := convert_from(decode(v_header, 'base64'), 'UTF8')::jsonb;
      EXCEPTION WHEN OTHERS THEN
        ctx := NULL; -- a malformed header must not block the change itself
      END;
    END IF;
  END IF;

  v_kind := CASE
    WHEN v_uid IS NOT NULL THEN 'editor'
    WHEN v_role = 'service_role' AND ctx ->> 'kind' IN ('claude', 'script') THEN ctx ->> 'kind'
    WHEN v_role IS NULL THEN coalesce(ctx ->> 'kind', 'unknown')
    ELSE 'unknown'
  END;

  v_dua_id := CASE WHEN TG_TABLE_NAME = 'duas' THEN r ->> 'id' ELSE r ->> 'dua_id' END::bigint;
  IF v_dua_id IS NULL AND r ? 'dua_line_id' THEN
    -- stays null when the line was deleted in the same step; tx_id still links the entries
    SELECT dl.dua_id INTO v_dua_id FROM dua_lines dl WHERE dl.id = (r ->> 'dua_line_id')::bigint;
  END IF;

  INSERT INTO audit_log
    (actor_kind, actor_id, actor_label, reason, ref, table_name, row_key, dua_id, language_code, action, changes)
  VALUES (
    v_kind,
    v_uid,
    CASE WHEN v_uid IS NULL THEN left(ctx ->> 'label', 200) END,
    left(nullif(trim(ctx ->> 'reason'), ''), 1000),
    left(ctx ->> 'ref', 200),
    TG_TABLE_NAME,
    coalesce(
      r ->> 'id',
      r ->> 'uuid',
      (r ->> 'collection_id') || ':' || (r ->> 'dua_id'),
      (r ->> 'user_id') || ':' || (r ->> 'language_code'),
      r ->> 'code'
    ),
    v_dua_id,
    r ->> 'language_code',
    lower(TG_OP),
    v_diff
  );
  RETURN NULL;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.audit_row() FROM PUBLIC, anon, authenticated;

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'duas', 'dua_infos', 'dua_lines', 'dua_line_texts', 'dua_recitations', 'dua_lines_has_recitations',
    'dua_references', 'reciters', 'languages', 'collections', 'collection_translations',
    'collection_has_duas', 'translation_editors'
  ] LOOP
    EXECUTE format(
      'CREATE TRIGGER %I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.audit_row()',
      t || '_audit', t
    );
  END LOOP;
END;
$$;
