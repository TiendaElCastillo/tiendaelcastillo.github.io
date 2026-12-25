-- Signed EnZona notice ingestion and exact order reconciliation.
CREATE OR REPLACE FUNCTION private.enzona_cup_reconcile_event(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_event private.enzona_cup_events%rowtype;
  v_order public.orders%rowtype;
  v_order_id uuid;
  v_count integer := 0;
  v_order_reference text;
BEGIN
  SELECT * INTO v_event
  FROM private.enzona_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Evento EnZona no encontrado.'; END IF;
  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object(
      'status',v_event.status,
      'order_id',v_event.candidate_order_id,
      'credit_verified',v_event.status='matched'
    );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices d
    WHERE d.id = v_event.device_id AND d.status = 'active'
  ) THEN
    UPDATE private.enzona_cup_events
    SET status='rejected',match_reason='device_revoked_before_match'
    WHERE id=p_event_id;
    INSERT INTO private.enzona_cup_audit(event_id,device_id,action,reason)
    VALUES (p_event_id,v_event.device_id,'event_rejected','device_revoked_before_match');
    RETURN jsonb_build_object('status','rejected','reason','device_revoked_before_match','credit_verified',false);
  END IF;

  SELECT count(*),(array_agg(o.id ORDER BY o.created_at ASC,o.id ASC))[1]
  INTO v_count,v_order_id
  FROM public.orders o
  WHERE o.payment_method='Transferencia CUP'
    AND o.payment_source='direct'
    AND o.payment_submethod='enzona'
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')),'[[:space:]]+','','g'))=v_event.transaction_reference
    AND round(coalesce(o.price,0),2)=v_event.amount
    AND o.payment_reported_amount IS NULL
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
    AND o.status IN ('pending','payment_review');

  UPDATE private.enzona_cup_events
  SET last_attempt_at=now(),match_reason=NULL
  WHERE id=p_event_id;

  IF v_count=0 THEN
    UPDATE private.enzona_cup_events
    SET match_reason='no_exact_enzona_order_yet'
    WHERE id=p_event_id;
    RETURN jsonb_build_object('status','pending','reason','no_exact_enzona_order_yet','credit_verified',false);
  END IF;

  IF v_count>1 THEN
    UPDATE private.enzona_cup_events
    SET status='ambiguous',match_reason='multiple_exact_enzona_orders'
    WHERE id=p_event_id;
    INSERT INTO private.enzona_cup_audit(event_id,device_id,action,reason,details)
    VALUES (p_event_id,v_event.device_id,'event_ambiguous','multiple_exact_enzona_orders',
      jsonb_build_object('candidate_count',v_count));
    RETURN jsonb_build_object('status','ambiguous','candidate_count',v_count,'credit_verified',false);
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id=v_order_id FOR UPDATE;
  IF NOT FOUND THEN
    UPDATE private.enzona_cup_events SET match_reason='candidate_disappeared' WHERE id=p_event_id;
    RETURN jsonb_build_object('status','pending','reason','candidate_disappeared','credit_verified',false);
  END IF;

  v_order_reference:=upper(regexp_replace(btrim(coalesce(v_order.payment_reference,'')),'[[:space:]]+','','g'));

  IF v_order.status='pending'
     OR v_order.proof_path IS NULL
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects so
       WHERE so.bucket_id='payment-proofs' AND so.name=v_order.proof_path
     ) THEN
    UPDATE private.enzona_cup_events
    SET match_reason='order_waiting_for_proof_or_player_validation'
    WHERE id=p_event_id;
    RETURN jsonb_build_object('status','pending','reason','order_waiting_for_proof_or_player_validation','credit_verified',false);
  END IF;

  IF v_order.status<>'payment_review'
     OR v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR v_order.payment_source IS DISTINCT FROM 'direct'
     OR v_order.payment_submethod IS DISTINCT FROM 'enzona'
     OR v_order.payment_confirmation_source IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_confirmation_transfer_event_id IS NOT NULL
     OR v_order.payment_confirmation_enzona_event_id IS NOT NULL
     OR v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status IS DISTINCT FROM 'not_submitted'
     OR v_order.payment_reported_amount IS NOT NULL
     OR round(coalesce(v_order.price,0),2) IS DISTINCT FROM v_event.amount
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR abs(extract(epoch FROM (v_order.created_at-v_event.posted_at)))>3600 THEN
    UPDATE private.enzona_cup_events
    SET status='conflict',match_reason='order_not_eligible_or_payment_data_changed'
    WHERE id=p_event_id;
    INSERT INTO private.enzona_cup_audit(event_id,order_id,device_id,action,reason)
    VALUES (p_event_id,v_order.id,v_event.device_id,'event_conflict','order_not_eligible_or_payment_data_changed');
    RETURN jsonb_build_object('status','conflict','reason','order_not_eligible_or_payment_data_changed','credit_verified',false);
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.enzona_cup_events e
    WHERE e.candidate_order_id=v_order.id AND e.id<>p_event_id
  ) THEN
    UPDATE private.enzona_cup_events
    SET status='conflict',match_reason='order_already_linked_to_other_enzona_event'
    WHERE id=p_event_id;
    INSERT INTO private.enzona_cup_audit(event_id,order_id,device_id,action,reason)
    VALUES (p_event_id,v_order.id,v_event.device_id,'event_conflict','order_already_linked_to_other_enzona_event');
    RETURN jsonb_build_object('status','conflict','reason','order_already_linked_to_other_enzona_event','credit_verified',false);
  END IF;

  UPDATE private.enzona_cup_events
  SET status='matched',candidate_order_id=v_order.id,matched_at=now(),
      match_reason='enzona_exact_amount_and_transaction_reference_match'
  WHERE id=p_event_id AND status='pending';
  IF NOT FOUND THEN RAISE EXCEPTION 'No se pudo reservar el evento EnZona de forma única.'; END IF;

  UPDATE public.orders
  SET status='processing',
      payment_confirmed_at=now(),
      payment_confirmed_by=NULL,
      paid_at=coalesce(paid_at,now()),
      payment_confirmation_source='enzona',
      payment_confirmation_enzona_event_id=p_event_id
  WHERE id=v_order.id
    AND status='payment_review'
    AND payment_confirmation_source IS NULL
    AND payment_confirmation_enzona_event_id IS NULL
    AND payment_confirmation_event_id IS NULL
    AND payment_confirmation_transfer_event_id IS NULL
    AND payment_confirmed_at IS NULL
    AND paid_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación EnZona. Se revirtió la confirmación.';
  END IF;

  INSERT INTO private.enzona_cup_audit(event_id,order_id,device_id,action,reason,details)
  VALUES (p_event_id,v_order.id,v_event.device_id,'payment_auto_confirmed',
    'enzona_exact_amount_and_transaction_reference_match',
    jsonb_build_object('amount_cup',v_event.amount,'transaction_reference',v_event.transaction_reference,'posted_at',v_event.posted_at));

  RETURN jsonb_build_object('status','matched','order_id',v_order.id,'credit_verified',true);
END;
$function$
;

CREATE OR REPLACE FUNCTION private.enzona_cup_reconcile_order_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_event_id uuid;
BEGIN
  IF NEW.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR NEW.payment_source IS DISTINCT FROM 'direct'
     OR NEW.payment_submethod IS DISTINCT FROM 'enzona'
     OR NEW.payment_reference IS NULL
     OR NEW.status NOT IN ('pending','payment_review') THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.enzona_cup_events e
    WHERE e.status='pending'
      AND e.transaction_reference=upper(regexp_replace(btrim(NEW.payment_reference),'[[:space:]]+','','g'))
      AND e.amount=round(coalesce(NEW.price,0),2)
      AND e.posted_at BETWEEN NEW.created_at - interval '60 minutes'
                          AND NEW.created_at + interval '60 minutes'
    ORDER BY e.posted_at,e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.enzona_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$
;

CREATE OR REPLACE FUNCTION public.enzona_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_source_sender text, p_amount numeric, p_currency text, p_transaction_reference text, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_existing private.enzona_cup_events%rowtype;
  v_event private.enzona_cup_events%rowtype;
  v_rows integer;
  v_result jsonb;
  v_reference text:=upper(coalesce(p_transaction_reference,''));
  v_expected_fingerprint text;
  v_payload_compatible boolean;
BEGIN
  IF coalesce(auth.jwt()->>'role','')<>'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_source_sender IS DISTINCT FROM 'EnZona'
     OR p_currency IS DISTINCT FROM 'CUP'
     OR p_amount IS NULL OR p_amount<=0 OR round(p_amount,2)<>p_amount
     OR v_reference !~ '^[A-Z0-9]{8,32}$'
     OR p_package_name IS NULL
     OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
     OR p_message_time_ms IS NULL OR p_message_time_ms<=0
     OR p_posted_at IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'El aviso EnZona contiene datos incompletos o no válidos.';
  END IF;

  v_expected_fingerprint:=encode(extensions.digest(convert_to(p_package_name||'|'||v_reference,'UTF8'),'sha256'),'hex');
  IF p_fingerprint<>v_expected_fingerprint THEN
    RAISE EXCEPTION 'La huella del aviso EnZona no coincide con sus datos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id=p_device_id AND status='active'
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'El lector no está emparejado o fue revocado.'; END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id,nonce,fingerprint)
  VALUES (p_device_id,p_nonce,p_fingerprint)
  ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_rows=ROW_COUNT;
  IF v_rows=0 THEN RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.'; END IF;

  INSERT INTO private.enzona_cup_events(
    device_id,fingerprint,source_sender,amount,currency,transaction_reference,
    package_name,message_time_ms,posted_at
  ) VALUES (
    p_device_id,p_fingerprint,'EnZona',round(p_amount,2),'CUP',v_reference,
    p_package_name,p_message_time_ms,p_posted_at
  )
  ON CONFLICT DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_existing
    FROM private.enzona_cup_events
    WHERE source_sender='EnZona'
      AND (transaction_reference=v_reference OR fingerprint=p_fingerprint)
    ORDER BY CASE WHEN transaction_reference=v_reference THEN 0 ELSE 1 END
    LIMIT 1
    FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'El aviso EnZona ya existe con una referencia incompatible.'; END IF;

    v_payload_compatible:=
      v_existing.source_sender='EnZona'
      AND v_existing.amount=round(p_amount,2)
      AND v_existing.currency=p_currency
      AND v_existing.transaction_reference=v_reference
      AND v_existing.package_name=p_package_name
      AND v_existing.message_time_ms=p_message_time_ms;

    UPDATE private.ete_cubacel_devices SET last_seen_at=now() WHERE id=p_device_id;

    IF NOT v_payload_compatible THEN
      INSERT INTO private.enzona_cup_audit(event_id,device_id,action,reason,details)
      VALUES (v_existing.id,p_device_id,'duplicate_reference_payload_conflict','same_reference_different_signed_payload',
        jsonb_build_object('stored_amount',v_existing.amount,'incoming_amount',round(p_amount,2),
          'stored_reference',v_existing.transaction_reference,'incoming_reference',v_reference));
      RETURN jsonb_build_object('accepted',true,'duplicate',true,'event_id',v_existing.id,
        'status','conflict','reason','duplicate_reference_payload_conflict','credit_verified',false);
    END IF;

    IF v_existing.status='pending' THEN
      v_result:=private.enzona_cup_reconcile_event(v_existing.id);
    ELSE
      v_result:=jsonb_build_object('status',v_existing.status,'credit_verified',v_existing.status='matched');
    END IF;

    INSERT INTO private.enzona_cup_audit(event_id,device_id,action,reason)
    VALUES (v_existing.id,p_device_id,'duplicate_notification_accepted','same_reference_and_signed_payload');

    RETURN jsonb_build_object('accepted',true,'duplicate',true,'event_id',v_existing.id) || v_result;
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at=now() WHERE id=p_device_id;
  v_result:=private.enzona_cup_reconcile_event(v_event.id);
  INSERT INTO private.enzona_cup_audit(event_id,device_id,action,reason)
  VALUES (v_event.id,p_device_id,'enzona_notification_received',coalesce(v_result->>'status','pending'));

  RETURN jsonb_build_object('accepted',true,'duplicate',false,'event_id',v_event.id) || v_result;
END;
$function$
;

REVOKE ALL ON FUNCTION private.enzona_cup_reconcile_event(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.enzona_cup_reconcile_event(uuid) TO service_role;
REVOKE ALL ON FUNCTION private.enzona_cup_reconcile_order_trigger() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.enzona_cup_ingest_event(uuid,uuid,text,text,numeric,text,text,text,bigint,timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.enzona_cup_ingest_event(uuid,uuid,text,text,numeric,text,text,text,bigint,timestamptz) TO service_role;
DROP TRIGGER IF EXISTS enzona_cup_reconcile_order ON public.orders;
CREATE TRIGGER enzona_cup_reconcile_order
AFTER INSERT OR UPDATE OF payment_method, payment_submethod, payment_reference, proof_path, status, player_id_validated, player_id_validated_at
ON public.orders FOR EACH ROW EXECUTE FUNCTION private.enzona_cup_reconcile_order_trigger();
