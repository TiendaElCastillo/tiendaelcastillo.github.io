BEGIN;

DO $migration$
DECLARE
  v_bad text := $bad$OR p_package_name !~ '^[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+$'$bad$;
  v_good text := $good$OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'$good$;
  v_proc record;
  v_definition text;
  v_found integer := 0;
  v_fixed integer := 0;
BEGIN
  FOR v_proc IN
    SELECT p.oid, p.oid::regprocedure::text AS signature
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname = 'transfer_cup_ingest_event'
      AND p.prokind = 'f'
  LOOP
    v_found := v_found + 1;
    v_definition := pg_get_functiondef(v_proc.oid);

    IF strpos(v_definition, v_bad) > 0 THEN
      v_definition := replace(v_definition, v_bad, v_good);
      EXECUTE v_definition;
      v_fixed := v_fixed + 1;
    ELSIF strpos(v_definition, v_good) = 0 THEN
      RAISE EXCEPTION
        'No se encontró la validación de package_name esperada en %; se cancela la migración.',
        v_proc.signature;
    END IF;
  END LOOP;

  IF v_found = 0 THEN
    RAISE EXCEPTION 'No existe public.transfer_cup_ingest_event; se cancela la migración.';
  END IF;

  RAISE NOTICE 'Validación de package_name verificada; funciones corregidas: %.', v_fixed;
END;
$migration$;

COMMIT;