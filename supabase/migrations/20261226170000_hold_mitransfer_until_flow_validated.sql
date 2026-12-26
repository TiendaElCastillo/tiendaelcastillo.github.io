-- MiTransfer remains a manual channel, but the exact successful-payment
-- screen has not yet been validated with the store owner. Keep it unavailable
-- at both proof-preparation and order-creation RPC boundaries until that flow
-- is confirmed. Existing orders can still be reviewed manually.
BEGIN;

DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.prepare_direct_order_proof(uuid,text,bigint,text)'::regprocedure
  ) INTO v_def;

  v_old := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'')';
  v_new := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''hipone'')';

  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la lista de submétodos en prepare_direct_order_proof.';
  END IF;

  v_def := replace(v_def, v_old, v_new);

  IF position(v_old in v_def) > 0 OR position(v_new in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo bloquear MiTransfer en la preparación del comprobante.';
  END IF;

  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_old := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'')';
  v_new := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''hipone'')';

  IF position(v_old in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la lista de submétodos en create_direct_order_with_payment_proof.';
  END IF;

  v_def := replace(v_def, v_old, v_new);

  IF position(v_old in v_def) > 0 OR position(v_new in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo bloquear la creación de pedidos MiTransfer.';
  END IF;

  EXECUTE v_def;
END
$migration$;

COMMIT;
