-- Only explicitly selected Transfermóvil orders may be auto-confirmed by
-- PAGOxMOVIL or auto-dispatched. Legacy CUP rows with NULL submethod are
-- intentionally left for manual review; their original channel is unknown.
BEGIN;

DO $migration$
DECLARE
  v_def text;
  v_old text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure)
  INTO v_def;

  v_old := E'    AND coalesce(o.payment_submethod, ''transfermovil'') = ''transfermovil''';
  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el filtro de submétodo en la conciliación BANDEC.';
  END IF;
  v_def := replace(v_def, v_old, E'    AND o.payment_submethod = ''transfermovil''');

  v_old := E'     OR coalesce(v_order.payment_submethod, ''transfermovil'') IS DISTINCT FROM ''transfermovil''';
  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la guarda final de submétodo en la conciliación BANDEC.';
  END IF;
  v_def := replace(v_def, v_old, E'     OR v_order.payment_submethod IS DISTINCT FROM ''transfermovil''');

  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
  v_old text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_order_trigger()'::regprocedure)
  INTO v_def;

  v_old := E'     OR coalesce(NEW.payment_submethod, ''transfermovil'') <> ''transfermovil''';
  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la guarda del trigger PAGOxMOVIL.';
  END IF;
  v_def := replace(v_def, v_old, E'     OR NEW.payment_submethod IS DISTINCT FROM ''transfermovil''');
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
  v_old text;
BEGIN
  SELECT pg_get_functiondef('public.claim_central_one_transfer_cup_order(uuid,uuid)'::regprocedure)
  INTO v_def;

  v_old := E'     OR coalesce(v_order.payment_submethod, ''transfermovil'') <> ''transfermovil''';
  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la guarda de submétodo en el claim BANDEC.';
  END IF;
  v_def := replace(v_def, v_old, E'     OR v_order.payment_submethod IS DISTINCT FROM ''transfermovil''');
  EXECUTE v_def;
END
$migration$;

COMMIT;
