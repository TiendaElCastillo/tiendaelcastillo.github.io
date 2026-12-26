DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_insert text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_old:='OR (p_payment_method = ''Transferencia CUP'' AND p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone''))';
  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la validación de submétodo obligatorio.';
  END IF;

  v_def:=replace(v_def,v_old,
    'OR (p_payment_method = ''Transferencia CUP'' AND (p_payment_submethod IS NULL OR p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'')))'
  );

  v_insert:=E'  IF v_draft.state <> ''ready'' OR v_draft.expires_at <= now() THEN';
  IF position(v_insert in v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el punto de validación de configuración en la reserva.';
  END IF;

  v_def:=replace(v_def,v_insert,
    E'  IF p_payment_method = ''Transferencia CUP'' AND NOT EXISTS (\n' ||
    E'    SELECT 1 FROM public.payment_methods pm\n' ||
    E'    WHERE pm.name = CASE p_payment_submethod\n' ||
    E'      WHEN ''transfermovil'' THEN ''Transferencia CUP''\n' ||
    E'      WHEN ''enzona'' THEN ''EnZona''\n' ||
    E'      WHEN ''mitransfer'' THEN ''Bolsa MiTransfer''\n' ||
    E'      WHEN ''hipone'' THEN ''Hipone''\n' ||
    E'      ELSE NULL\n' ||
    E'    END\n' ||
    E'      AND pm.active IS TRUE\n' ||
    E'      AND length(btrim(coalesce(pm.instructions,''''))) > 0\n' ||
    E'  ) THEN\n' ||
    E'    RAISE EXCEPTION ''El método CUP elegido no está configurado o fue desactivado por la tienda.'';\n' ||
    E'  END IF;\n\n' ||
    v_insert
  );

  IF position('p_payment_submethod IS NULL OR p_payment_submethod NOT IN' in v_def)=0
     OR position('pm.active IS TRUE' in v_def)=0
     OR position('Bolsa MiTransfer' in v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo endurecer la selección CUP en la creación atómica del pedido.';
  END IF;

  EXECUTE v_def;
END
$migration$;
