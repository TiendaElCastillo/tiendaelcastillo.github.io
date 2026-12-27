DO $migration$
DECLARE v_def text; v_start integer; v_end integer; v_new text;
BEGIN
  SELECT pg_get_functiondef('private.submit_payment_proof(uuid,text,text,text,numeric)'::regprocedure) INTO v_def;
  v_start:=position(E'  IF v_order.payment_method = ''Saldo móvil'' THEN' in v_def);
  v_end:=position(E'  IF v_order.payment_method = ''Transferencia CUP'' THEN' in substring(v_def from v_start));
  IF v_start=0 OR v_end=0 THEN RAISE EXCEPTION 'No se encontró la validación de métodos de submit_payment_proof.'; END IF;
  v_end:=v_start+v_end-1;
  v_new:=E'  IF v_order.payment_method = ''Saldo móvil'' THEN\n' ||
    E'    IF v_phone_digits !~ ''^[0-9]{8,15}$'' OR v_phone !~ ''^[+]?[0-9]{8,15}$'' THEN\n' ||
    E'      RAISE EXCEPTION ''Escribe un número móvil válido desde el que realizaste el pago.'';\n' ||
    E'    END IF;\n' ||
    E'  ELSIF v_order.payment_method = ''Transferencia CUP''\n' ||
    E'     AND coalesce(v_order.payment_submethod,''transfermovil'') = ''transfermovil''\n' ||
    E'     AND nullif(btrim(coalesce(p_sender_phone,'''')),'''') IS NOT NULL THEN\n' ||
    E'    IF v_phone_digits !~ ''^[0-9]{8,15}$'' OR v_phone !~ ''^[+]?[0-9]{8,15}$'' THEN\n' ||
    E'      RAISE EXCEPTION ''Si indicas el móvil de origen para Transfermóvil, debe ser un número válido.'';\n' ||
    E'    END IF;\n' ||
    E'  ELSIF v_order.payment_method = ''Transferencia CUP''\n' ||
    E'     AND coalesce(v_order.payment_submethod,''transfermovil'') <> ''transfermovil''\n' ||
    E'     AND nullif(btrim(coalesce(p_sender_phone,'''')),'''') IS NOT NULL THEN\n' ||
    E'    RAISE EXCEPTION ''Este submétodo CUP no utiliza un teléfono de origen.'';\n' ||
    E'  END IF;\n\n';
  v_def:=substring(v_def from 1 for v_start-1)||v_new||substring(v_def from v_end);
  v_start:=position(E'  IF v_order.payment_method = ''Transferencia CUP'' THEN' in v_def);
  v_end:=position(E'  ELSIF v_order.payment_method = ''Saldo móvil'' THEN' in substring(v_def from v_start));
  IF v_start=0 OR v_end=0 THEN RAISE EXCEPTION 'No se encontró el bloque de referencia CUP de submit_payment_proof.'; END IF;
  v_end:=v_start+v_end-1;
  v_new:=E'  IF v_order.payment_method = ''Transferencia CUP'' THEN\n' ||
    E'    IF coalesce(v_order.payment_submethod,''transfermovil'') NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'') THEN\n' ||
    E'      RAISE EXCEPTION ''Selecciona un submétodo CUP válido.'';\n' ||
    E'    END IF;\n' ||
    E'    IF coalesce(v_order.payment_submethod,''transfermovil'') IN (''transfermovil'',''enzona'')\n' ||
    E'       AND (v_reference IS NULL OR v_reference !~ ''^[A-Z0-9]{8,32}$'') THEN\n' ||
    E'      RAISE EXCEPTION ''Escribe el número de operación válido de Transfermóvil o EnZona.'';\n' ||
    E'    END IF;\n' ||
    E'    IF coalesce(v_order.payment_submethod,''transfermovil'') IN (''mitransfer'',''hipone'')\n' ||
    E'       AND v_reference IS NOT NULL AND (length(v_reference)<3 OR length(v_reference)>100) THEN\n' ||
    E'      RAISE EXCEPTION ''La referencia opcional debe tener entre 3 y 100 caracteres.'';\n' ||
    E'    END IF;\n' ||
    E'    IF p_reported_amount IS NOT NULL THEN\n' ||
    E'      RAISE EXCEPTION ''No envíes un importe manual para la transferencia CUP.'';\n' ||
    E'    END IF;\n' ||
    E'    IF v_reference IS NOT NULL THEN\n' ||
    E'      PERFORM pg_advisory_xact_lock(hashtextextended(''castle-payment-reference:CUP:'' || coalesce(v_order.payment_submethod,''transfermovil'') || '':'' || v_reference, 0));\n' ||
    E'      IF EXISTS (\n' ||
    E'        SELECT 1 FROM public.orders o\n' ||
    E'        WHERE o.id <> p_order_id\n' ||
    E'          AND o.payment_method = ''Transferencia CUP''\n' ||
    E'          AND coalesce(o.payment_submethod,''transfermovil'') = coalesce(v_order.payment_submethod,''transfermovil'')\n' ||
    E'          AND upper(regexp_replace(coalesce(o.payment_reference,''''), ''[[:space:]]+'', '''', ''g'')) = v_reference\n' ||
    E'          AND o.status IN (''payment_review'',''processing'',''completed'',''rejected'')\n' ||
    E'      ) THEN\n' ||
    E'        RAISE EXCEPTION ''Ese número de operación ya fue utilizado en otro pedido del mismo método.'';\n' ||
    E'      END IF;\n' ||
    E'      IF EXISTS (\n' ||
    E'        SELECT 1 FROM public.wallet_deposits d\n' ||
    E'        WHERE d.payment_method = ''Transferencia CUP''\n' ||
    E'          AND upper(regexp_replace(coalesce(d.payment_reference,''''), ''[[:space:]]+'', '''', ''g'')) = v_reference\n' ||
    E'      ) THEN\n' ||
    E'        RAISE EXCEPTION ''Ese número de operación ya fue utilizado en un depósito de wallet.'';\n' ||
    E'      END IF;\n' ||
    E'    END IF;\n';
  v_def:=substring(v_def from 1 for v_start-1)||v_new||substring(v_def from v_end);
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE v_def text; v_old text;
BEGIN
  SELECT pg_get_functiondef('private.prepare_direct_order_proof(uuid,text,bigint)'::regprocedure) INTO v_def;
  v_def:=replace(v_def,
    'CREATE OR REPLACE FUNCTION private.prepare_direct_order_proof(p_order_id uuid, p_content_type text, p_file_size bigint)',
    'CREATE OR REPLACE FUNCTION private.prepare_direct_order_proof(p_order_id uuid, p_content_type text, p_file_size bigint, p_payment_submethod text)');
  v_def:=replace(v_def,
    '  IF p_order_id IS NULL THEN',
    '  IF p_payment_submethod IS NOT NULL AND p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone'') THEN RAISE EXCEPTION ''El submétodo CUP no es válido.''; END IF;' || E'\n' ||
    '  IF p_order_id IS NULL THEN');
  v_old:='    order_id, user_id, object_path, content_type, file_size,' || E'\n' || '    state, expires_at, updated_at';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el INSERT de prepare_direct_order_proof.'; END IF;
  v_def:=replace(v_def,v_old,'    order_id, user_id, object_path, content_type, file_size, payment_submethod,' || E'\n' || '    state, expires_at, updated_at');
  v_old:='    p_order_id, v_uid, v_object_path, p_content_type, p_file_size,' || E'\n' || '    ''ready'', now() + interval ''24 hours'', now()';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el VALUES de prepare_direct_order_proof.'; END IF;
  v_def:=replace(v_def,v_old,'    p_order_id, v_uid, v_object_path, p_content_type, p_file_size, p_payment_submethod,' || E'\n' || '    ''ready'', now() + interval ''24 hours'', now()');
  v_old:='      file_size = EXCLUDED.file_size,' || E'\n' || '      state = ''ready'',';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el UPSERT de prepare_direct_order_proof.'; END IF;
  v_def:=replace(v_def,v_old,'      file_size = EXCLUDED.file_size,' || E'\n' || '      payment_submethod = EXCLUDED.payment_submethod,' || E'\n' || '      state = ''ready'',');
  IF position('p_payment_submethod text' in v_def)=0 OR position('payment_submethod = EXCLUDED.payment_submethod' in v_def)=0 THEN RAISE EXCEPTION 'No se pudo adaptar prepare_direct_order_proof.'; END IF;
  EXECUTE v_def;
END
$migration$;

CREATE OR REPLACE FUNCTION public.prepare_direct_order_proof(p_order_id uuid,p_content_type text,p_file_size bigint,p_payment_submethod text)
RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$ SELECT private.prepare_direct_order_proof($1,$2,$3,$4); $function$;
REVOKE ALL ON FUNCTION private.prepare_direct_order_proof(uuid,text,bigint,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.prepare_direct_order_proof(uuid,text,bigint,text) TO authenticated;
REVOKE ALL ON FUNCTION public.prepare_direct_order_proof(uuid,text,bigint,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.prepare_direct_order_proof(uuid,text,bigint,text) TO authenticated;

DO $migration$
DECLARE v_def text; v_old text;
BEGIN
  SELECT pg_get_functiondef('private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text)'::regprocedure) INTO v_def;
  v_def:=replace(v_def,
    'CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_proof(p_order_id uuid, p_product_id uuid, p_player_id text, p_player_name text, p_payment_method text, p_player_id_validation_token uuid, p_privacy_policy_version text, p_reference text, p_sender_phone text)',
    'CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_proof(p_order_id uuid, p_product_id uuid, p_player_id text, p_player_name text, p_payment_method text, p_player_id_validation_token uuid, p_privacy_policy_version text, p_reference text, p_sender_phone text, p_payment_submethod text)');
  v_old:='     OR p_payment_method NOT IN (''Transferencia CUP'', ''Saldo móvil'', ''USDT'') THEN';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró validación de método en create_direct_order_with_payment_proof.'; END IF;
  v_def:=replace(v_def,v_old,
    '     OR p_payment_method NOT IN (''Transferencia CUP'', ''Saldo móvil'', ''USDT'')' ||
    ' OR (p_payment_method = ''Transferencia CUP'' AND p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''hipone''))' ||
    ' OR (p_payment_method <> ''Transferencia CUP'' AND p_payment_submethod IS NOT NULL) THEN');
  v_old:='  IF v_draft.state = ''attached'' THEN';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró la reserva adjunta en create_direct_order_with_payment_proof.'; END IF;
  v_def:=replace(v_def,v_old,'  IF v_draft.payment_submethod IS DISTINCT FROM p_payment_submethod THEN RAISE EXCEPTION ''El submétodo del pedido no coincide con el reservado junto al comprobante.''; END IF;' || E'\n' || v_old);
  v_old:=E'       OR v_order.payment_method IS DISTINCT FROM p_payment_method THEN';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el control de pedido existente.'; END IF;
  v_def:=replace(v_def,v_old,E'       OR v_order.payment_method IS DISTINCT FROM p_payment_method\n       OR (v_order.payment_submethod IS NOT NULL AND v_order.payment_submethod IS DISTINCT FROM p_payment_submethod) THEN');
  v_old:=E'      payment_method, status, player_id_validation_token,\n      privacy_consent_at, privacy_policy_version';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el INSERT de orders.'; END IF;
  v_def:=replace(v_def,v_old,E'      payment_method, payment_submethod, status, player_id_validation_token,\n      privacy_consent_at, privacy_policy_version');
  v_old:=E'      p_payment_method, ''pending'', p_player_id_validation_token,\n      now(), left(coalesce(p_privacy_policy_version, ''2026-11-06-v1''), 64)';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontraron los VALUES de orders.'; END IF;
  v_def:=replace(v_def,v_old,E'      p_payment_method, p_payment_submethod, ''pending'', p_player_id_validation_token,\n      now(), left(coalesce(p_privacy_policy_version, ''2026-11-06-v1''), 64)');
  v_old:='  v_result := private.submit_payment_proof(';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'No se encontró la llamada a submit_payment_proof.'; END IF;
  v_def:=replace(v_def,v_old,
    '  IF p_payment_submethod IS NOT NULL THEN' || E'\n' ||
    '    UPDATE public.orders SET payment_submethod=p_payment_submethod WHERE id=p_order_id AND user_id=v_uid AND payment_method=''Transferencia CUP'' AND payment_submethod IS NULL;' || E'\n' ||
    '  END IF;' || E'\n\n' || v_old);
  IF position('p_payment_submethod text' in v_def)=0 OR position('v_draft.payment_submethod IS DISTINCT FROM p_payment_submethod' in v_def)=0 OR position('payment_submethod, status' in v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo construir create_direct_order_with_payment_proof con submétodo.';
  END IF;
  EXECUTE v_def;
END
$migration$;

CREATE OR REPLACE FUNCTION public.create_direct_order_with_payment_proof(
  p_order_id uuid,p_product_id uuid,p_player_id text,p_player_name text,p_payment_method text,
  p_player_id_validation_token uuid,p_privacy_policy_version text,p_reference text,p_sender_phone text,p_payment_submethod text
) RETURNS jsonb LANGUAGE sql SET search_path TO ''
AS $function$
  SELECT private.create_direct_order_with_payment_proof($1,$2,$3,$4,$5,$6,$7,$8,$9,$10);
$function$;
REVOKE ALL ON FUNCTION private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text) TO authenticated;
REVOKE ALL ON FUNCTION public.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text) TO authenticated;

REVOKE ALL ON FUNCTION private.submit_payment_proof(uuid,text,text,text,numeric) FROM PUBLIC, anon, authenticated, service_role;
