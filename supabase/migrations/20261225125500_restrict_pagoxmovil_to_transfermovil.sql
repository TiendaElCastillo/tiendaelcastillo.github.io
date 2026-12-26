DO $migration$
DECLARE v_def text; v_start integer; v_end integer; v_new text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure) INTO v_def;
  v_start:=position(E'      IF NEW.payment_method = ''Transferencia CUP'' THEN' in v_def);
  v_end:=position(E'      ELSIF NEW.payment_method = ''Saldo móvil'' THEN' in substring(v_def from v_start));
  IF v_start=0 OR v_end=0 THEN RAISE EXCEPTION 'No se encontró el bloque CUP de guard_order_status_update.'; END IF;
  v_end:=v_start+v_end-1;
  v_new:=E'      IF NEW.payment_method = ''Transferencia CUP'' THEN\n' ||
    E'        IF coalesce(NEW.payment_submethod,''transfermovil'') NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'')\n' ||
    E'           OR (coalesce(NEW.payment_submethod,''transfermovil'') IN (''transfermovil'',''enzona'') AND (NEW.payment_reference IS NULL OR btrim(NEW.payment_reference) !~ ''^[A-Z0-9]{8,32}$''))\n' ||
    E'           OR (coalesce(NEW.payment_submethod,''transfermovil'') IN (''mitransfer'',''hipone'') AND NEW.payment_reference IS NOT NULL AND (length(btrim(NEW.payment_reference))<3 OR length(btrim(NEW.payment_reference))>100))\n' ||
    E'           OR (coalesce(NEW.payment_submethod,''transfermovil'') = ''transfermovil'' AND nullif(btrim(coalesce(NEW.payment_sender_phone,'''')),'''') IS NOT NULL AND v_sender_digits !~ ''^53[56][0-9]{7}$'')\n' ||
    E'           OR (coalesce(NEW.payment_submethod,''transfermovil'') <> ''transfermovil'' AND nullif(btrim(coalesce(NEW.payment_sender_phone,'''')),'''') IS NOT NULL)\n' ||
    E'           OR NEW.payment_reported_amount IS NOT NULL THEN\n' ||
    E'          RAISE EXCEPTION ''No se puede enviar a revisión: comprueba el método CUP, su referencia y el comprobante.'';\n' ||
    E'        END IF;\n\n';
  v_def:=substring(v_def from 1 for v_start-1)||v_new||substring(v_def from v_end);
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE v_def text; v_old text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_order_trigger()'::regprocedure) INTO v_def;
  v_old:=E'  IF NEW.payment_method <> ''Transferencia CUP''\n     OR NEW.payment_source <> ''direct''\n     OR NEW.payment_reference IS NULL';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el guard inicial del trigger PAGOxMOVIL.'; END IF;
  v_def:=replace(v_def,v_old,
    E'  IF NEW.payment_method <> ''Transferencia CUP''\n     OR NEW.payment_source <> ''direct''\n     OR coalesce(NEW.payment_submethod,''transfermovil'') <> ''transfermovil''\n     OR NEW.payment_reference IS NULL');
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE v_def text; v_old text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure) INTO v_def;
  v_old:=E'    AND o.payment_source = ''direct''\n    AND upper(regexp_replace';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el filtro de pedidos en transfer_cup_reconcile_event.'; END IF;
  v_def:=replace(v_def,v_old,
    E'    AND o.payment_source = ''direct''\n    AND coalesce(o.payment_submethod,''transfermovil'') = ''transfermovil''\n    AND upper(regexp_replace');
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE v_def text; v_old text;
BEGIN
  SELECT pg_get_functiondef('public.claim_central_one_transfer_cup_order(uuid,uuid)'::regprocedure) INTO v_def;
  v_old:=E'     OR v_order.payment_method IS DISTINCT FROM ''Transferencia CUP''\n     OR v_order.status <> ''processing''';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró la guarda del pedido en claim_central_one_transfer_cup_order.'; END IF;
  v_def:=replace(v_def,v_old,
    E'     OR v_order.payment_method IS DISTINCT FROM ''Transferencia CUP''\n     OR coalesce(v_order.payment_submethod,''transfermovil'') <> ''transfermovil''\n     OR v_order.status <> ''processing''');
  EXECUTE v_def;
END
$migration$;
