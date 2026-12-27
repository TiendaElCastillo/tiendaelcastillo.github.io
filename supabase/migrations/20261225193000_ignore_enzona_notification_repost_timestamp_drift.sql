DO $migration$
DECLARE
  v_def text;
  v_old text;
BEGIN
  SELECT pg_get_functiondef(
    'public.enzona_cup_ingest_event(uuid,uuid,text,text,numeric,text,text,text,bigint,timestamptz)'::regprocedure
  ) INTO v_def;

  v_old:=E'      AND v_existing.package_name=p_package_name\n      AND v_existing.message_time_ms=p_message_time_ms;';
  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la comparación de duplicados de EnZona.';
  END IF;

  -- Android may repost an existing notification with a different OS timestamp.
  -- The original event time stays canonical; compare signed payment identity and
  -- amount, but do not turn harmless notification-time drift into a bank conflict.
  v_def:=replace(v_def,v_old,
    E'      AND v_existing.package_name=p_package_name;'
  );

  IF position('v_existing.message_time_ms=p_message_time_ms' in v_def)>0 THEN
    RAISE EXCEPTION 'La comparación de duplicados EnZona aún depende del timestamp de la notificación.';
  END IF;

  EXECUTE v_def;
END
$migration$;
