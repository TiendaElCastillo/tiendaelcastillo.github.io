-- Only explicitly selected Transfermóvil orders may be auto-confirmed by
-- PAGOxMOVIL or auto-dispatched. Legacy CUP rows with NULL submethod are
-- intentionally left for manual review; their original channel is unknown.
BEGIN;

DO $migration$
DECLARE
  v_def text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure)
  INTO v_def;

  -- pg_get_functiondef may normalize whitespace; match SQL expressions, not
  -- exact indentation. This patches candidate selection and the final claim guard.
  v_def := regexp_replace(
    v_def,
    'coalesce\(o\.payment_submethod,\s*''transfermovil''\)\s*=\s*''transfermovil''',
    'o.payment_submethod = ''transfermovil''',
    'g'
  );
  v_def := regexp_replace(
    v_def,
    'coalesce\(v_order\.payment_submethod,\s*''transfermovil''\)\s+IS DISTINCT FROM\s+''transfermovil''',
    'v_order.payment_submethod IS DISTINCT FROM ''transfermovil''',
    'g'
  );

  IF v_def ~ 'coalesce\(o\.payment_submethod,\s*''transfermovil''\)'
     OR v_def ~ 'coalesce\(v_order\.payment_submethod,\s*''transfermovil''\)'
     OR position('o.payment_submethod = ''transfermovil''' in v_def) = 0
     OR position('v_order.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo restringir la conciliación BANDEC a Transfermóvil explícito.';
  END IF;

  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_order_trigger()'::regprocedure)
  INTO v_def;

  v_def := regexp_replace(
    v_def,
    'coalesce\(NEW\.payment_submethod,\s*''transfermovil''\)\s*<>\s*''transfermovil''',
    'NEW.payment_submethod IS DISTINCT FROM ''transfermovil''',
    'g'
  );

  IF v_def ~ 'coalesce\(NEW\.payment_submethod,\s*''transfermovil''\)'
     OR position('NEW.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo restringir el trigger PAGOxMOVIL a Transfermóvil explícito.';
  END IF;

  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
BEGIN
  SELECT pg_get_functiondef('public.claim_central_one_transfer_cup_order(uuid,uuid)'::regprocedure)
  INTO v_def;

  v_def := regexp_replace(
    v_def,
    'coalesce\(v_order\.payment_submethod,\s*''transfermovil''\)\s*<>\s*''transfermovil''',
    'v_order.payment_submethod IS DISTINCT FROM ''transfermovil''',
    'g'
  );

  IF v_def ~ 'coalesce\(v_order\.payment_submethod,\s*''transfermovil''\)'
     OR position('v_order.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo restringir el claim BANDEC a Transfermóvil explícito.';
  END IF;

  EXECUTE v_def;
END
$migration$;

COMMIT;
