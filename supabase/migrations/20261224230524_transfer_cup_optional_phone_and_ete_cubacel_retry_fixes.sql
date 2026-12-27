-- BANDEC sender phone is optional, and when supplied is an additional comparison.

-- ETECSA retry must not be blocked by payment_reported_amount being NULL (the checkout contract).

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_event(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_event private.transfer_cup_events%rowtype;
  v_order public.orders%rowtype;
  v_candidate_id uuid;
  v_count integer := 0;
  v_current jsonb;
  v_order_phone text;
  v_order_reference text;
BEGIN
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Evento de transferencia no encontrado.'; END IF;
  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object(
      'status', v_event.status,
      'order_id', v_event.candidate_order_id,
      'credit_verified', v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices
    WHERE id = v_event.device_id AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'rejected', match_reason = 'device_revoked_before_match'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_rejected', 'device_revoked_before_match');
    RETURN jsonb_build_object('status', 'rejected', 'reason', 'device_revoked_before_match');
  END IF;

  v_current := private.transfer_cup_current_receiver_account();
  IF v_current IS NULL
     OR v_event.recipient_account_hash IS DISTINCT FROM v_current->>'account_hash'
     OR v_event.recipient_account_last4 IS DISTINCT FROM v_current->>'last_four'
     OR v_current->>'bank_code' IS DISTINCT FROM 'BANDEC' THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_recipient_mismatch',
        match_reason = 'notification_recipient_does_not_match_current_checkout_bandec_account'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_manual_review', 'recipient_does_not_match_checkout',
            jsonb_build_object('account_last4', v_event.recipient_account_last4));
    RETURN jsonb_build_object('status', 'manual_review_recipient_mismatch');
  END IF;


  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_recipient_accounts
    WHERE account_hash = v_event.recipient_account_hash
      AND bank_code = 'BANDEC'
      AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_unknown_recipient',
        match_reason = 'recipient_account_not_registered_as_bandec'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_manual_review', 'unknown_bandec_recipient',
            jsonb_build_object('account_last4', v_event.recipient_account_last4));
    RETURN jsonb_build_object('status', 'manual_review_unknown_recipient');
  END IF;


  -- A previously consumed reference cannot be reassigned to another order.
  IF EXISTS (
    SELECT 1
    FROM public.orders o
    WHERE o.payment_method = 'Transferencia CUP'
      AND o.payment_source = 'direct'
      AND upper(regexp_replace(btrim(coalesce(o.payment_reference, '')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
      AND o.status NOT IN ('pending', 'payment_review')
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'transaction_reference_already_used_by_another_order'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_conflict', 'transaction_reference_already_used');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'transaction_reference_already_used');
  END IF;

  SELECT count(*), min(o.id::text)::uuid
  INTO v_count, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Transferencia CUP'
    AND o.payment_source = 'direct'
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference, '')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
    AND (
      v_event.sender_phone IS NULL
      OR nullif(btrim(coalesce(o.payment_sender_phone, '')), '') IS NULL
      OR (
        CASE
          WHEN length(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')
        END
      ) = v_event.sender_phone
    )
    AND round(coalesce(o.price, 0), 2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
    AND o.status IN ('pending', 'payment_review');

  UPDATE private.transfer_cup_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    UPDATE private.transfer_cup_events
    SET status = 'ambiguous', match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_ambiguous', 'multiple_exact_orders',
            jsonb_build_object('candidate_count', v_count));
    RETURN jsonb_build_object('status', 'ambiguous', 'candidate_count', v_count);
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = v_candidate_id FOR UPDATE;
  IF NOT FOUND THEN
    UPDATE private.transfer_cup_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'candidate_disappeared');
  END IF;

  v_order_reference := upper(regexp_replace(btrim(coalesce(v_order.payment_reference, '')), '[[:space:]]+', '', 'g'));
  v_order_phone := CASE
    WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
      AND left(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
    THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
    ELSE regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g')
  END;

  IF v_order.status = 'pending' OR v_order.proof_path IS NULL
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     ) THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'order_waiting_for_proof_or_player_validation'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_waiting_for_proof_or_player_validation');
  END IF;

  IF v_order.status <> 'payment_review'
     OR v_order.payment_confirmation_source IS NOT NULL
     OR v_order.payment_confirmation_transfer_event_id IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status IS DISTINCT FROM 'not_submitted'
     OR v_order.payment_reported_amount IS NOT NULL
     OR round(coalesce(v_order.price, 0), 2) IS DISTINCT FROM v_event.amount
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR (v_event.sender_phone IS NOT NULL AND nullif(btrim(coalesce(v_order.payment_sender_phone, '')), '') IS NOT NULL AND v_order_phone IS DISTINCT FROM v_event.sender_phone)
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 3600 THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_payment_data_changed'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_payment_data_changed');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_or_payment_data_changed');
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.transfer_cup_events other_event
    WHERE other_event.candidate_order_id = v_order.id
      AND other_event.id <> p_event_id
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_already_linked_to_other_transfer_event'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_already_linked_to_other_transfer_event');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_already_linked_to_other_transfer_event');
  END IF;

  -- Mark the event before updating the order so the order trigger cannot re-enter
  -- this same pending event. Both updates commit or roll back together.
  UPDATE private.transfer_cup_events
  SET status = 'matched',
      candidate_order_id = v_order.id,
      matched_at = now(),
      credit_verified_at = coalesce(credit_verified_at, now()),
      bank_credit_event_ref = v_event.transaction_reference,
      match_reason = CASE
        WHEN v_event.sender_phone IS NULL
          THEN 'bandec_exact_recipient_amount_reference_match_without_sender_phone'
        ELSE 'bandec_exact_recipient_amount_reference_and_sender_match'
      END
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento BANDEC de forma única.';
  END IF;

  UPDATE public.orders
  SET status = 'processing',
      payment_confirmed_at = now(),
      payment_confirmed_by = NULL,
      paid_at = coalesce(paid_at, now()),
      payment_confirmation_source = 'transfermovil',
      payment_confirmation_transfer_event_id = p_event_id
  WHERE id = v_order.id
    AND status = 'payment_review'
    AND payment_confirmation_source IS NULL
    AND payment_confirmation_transfer_event_id IS NULL
    AND payment_confirmed_at IS NULL
    AND payment_confirmed_by IS NULL
    AND paid_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación BANDEC. Se revirtió toda la confirmación.';
  END IF;

  INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed',
    CASE
      WHEN v_event.sender_phone IS NULL
        THEN 'bandec_exact_recipient_amount_reference_match_without_sender_phone'
      ELSE 'bandec_exact_recipient_amount_reference_and_sender_match'
    END,
    jsonb_build_object(
      'bank_code', 'BANDEC',
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'sender_phone_checked', v_event.sender_phone IS NOT NULL,
      'transaction_reference', v_event.transaction_reference,
      'recipient_account_last4', v_event.recipient_account_last4,
      'operation_date', v_event.operation_date,
      'posted_at', v_event.posted_at
    )
  );

  RETURN jsonb_build_object(
    'status', 'matched',
    'order_id', v_order.id,
    'credit_verified', true
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_order_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.payment_method <> 'Transferencia CUP'
     OR NEW.payment_source <> 'direct'
     OR NEW.payment_reference IS NULL
     THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.transfer_cup_events e
    WHERE e.status = 'pending'
      AND e.transaction_reference = upper(regexp_replace(btrim(NEW.payment_reference), '\s+', '', 'g'))
      AND e.amount = round(coalesce(NEW.price,0),2)
      AND e.posted_at BETWEEN NEW.created_at - interval '60 minutes'
                          AND NEW.created_at + interval '60 minutes'
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.transfer_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.claim_central_one_transfer_cup_order(p_order_id uuid, p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_product public.products%rowtype;
  v_event private.transfer_cup_events%rowtype;
  v_current jsonb;
  v_key text;
  v_target_schema_supported boolean := false;
  v_order_phone text;
  v_order_reference text;
BEGIN
  IF coalesce(auth.jwt()->>'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No encontramos ese pedido.'; END IF;

  IF v_order.central_one_order_id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'claim_status', 'already_submitted',
      'provider_order_id', v_order.central_one_order_id,
      'reference_code', v_order.central_one_reference_code,
      'provider_status', v_order.central_one_status
    );
  END IF;

  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id = p_event_id
    AND status = 'matched'
    AND candidate_order_id = p_order_id
    AND credit_verified_at IS NOT NULL
    AND bank_credit_event_ref = transaction_reference
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La transferencia BANDEC todavía no tiene un abono verificado y vinculado a este pedido.';
  END IF;

  v_current := private.transfer_cup_current_receiver_account();
  v_order_reference := upper(regexp_replace(btrim(coalesce(v_order.payment_reference, '')), '[[:space:]]+', '', 'g'));
  v_order_phone := CASE
    WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
      AND left(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
    THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
    ELSE regexp_replace(coalesce(v_order.payment_sender_phone, ''), '[^0-9]', '', 'g')
  END;

  IF v_current IS NULL
     OR v_event.recipient_account_hash IS DISTINCT FROM v_current->>'account_hash'
     OR v_event.recipient_account_last4 IS DISTINCT FROM v_current->>'last_four'
     OR v_current->>'bank_code' IS DISTINCT FROM 'BANDEC'
     OR NOT EXISTS (
       SELECT 1 FROM private.transfer_cup_recipient_accounts a
       WHERE a.account_hash = v_event.recipient_account_hash
         AND a.bank_code = 'BANDEC'
         AND a.status = 'active'
     )
     OR v_order.payment_confirmation_source IS DISTINCT FROM 'transfermovil'
     OR v_order.payment_confirmation_transfer_event_id IS DISTINCT FROM p_event_id
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_source IS DISTINCT FROM 'direct'
     OR v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR v_order.status <> 'processing'
     OR v_order.payment_confirmed_at IS NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NULL
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.provider_product_id IS NULL
     OR v_order.provider_region IS NULL THEN
    RAISE EXCEPTION 'El pago BANDEC no conserva una confirmación automática válida. No se enviará la recarga.';
  END IF;

  IF round(coalesce(v_order.price, 0), 2) IS DISTINCT FROM v_event.amount
     OR v_order.payment_reported_amount IS NOT NULL
     OR (v_event.sender_phone IS NOT NULL AND nullif(btrim(coalesce(v_order.payment_sender_phone, '')), '') IS NOT NULL AND v_order_phone IS DISTINCT FROM v_event.sender_phone)
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 3600
     OR NOT (v_order.central_one_status = ANY(ARRAY['not_submitted', 'submitting', 'retryable', 'unknown'])) THEN
    RAISE EXCEPTION 'Los datos del pago BANDEC o del pedido cambiaron. Se bloqueó el envío.';
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = v_order.product_id;
  IF NOT FOUND OR v_product.active IS DISTINCT FROM true
     OR v_product.provider_product_id IS DISTINCT FROM v_order.provider_product_id
     OR upper(coalesce(v_product.provider_region, '')) <> upper(coalesce(v_order.provider_region, ''))
     OR coalesce(v_product.provider_validation_supported, false) IS DISTINCT FROM true
     OR lower(coalesce(v_product.provider_status, '')) <> 'active'
     OR v_product.provider_in_stock IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'El paquete ya no está habilitado o disponible en Central One.';
  END IF;

  IF lower(coalesce(v_product.game, '')) = 'mobile legends: bang bang'
     AND upper(coalesce(v_product.provider_region, '')) <> 'GLOBAL' THEN
    RAISE EXCEPTION 'Mobile Legends solo se vende en la región GLOBAL. Este pedido no se enviará.';
  END IF;

  IF lower(coalesce(v_product.game, '')) = 'mobile legends: bang bang' THEN
    v_target_schema_supported := private.mobile_legends_target_schema_supported(
      v_product.provider_target_fields, v_product.provider_target_schema
    );
  ELSE
    v_target_schema_supported := coalesce(
      private.additional_game_target_schema_supported(
        v_product.provider_target_fields, v_product.provider_target_schema
      ),
      false
    );
  END IF;

  IF coalesce(v_product.provider_requires_target, false) IS DISTINCT FROM true
     OR NOT v_target_schema_supported THEN
    RAISE EXCEPTION 'El formato de datos del jugador cambió. La recarga quedó bloqueada.';
  END IF;

  IF v_order.central_one_status = 'submitting'
     AND v_order.central_one_submitted_at > now() - interval '90 seconds' THEN
    RETURN jsonb_build_object('claim_status', 'in_progress');
  END IF;

  v_key := coalesce(
    v_order.central_one_idempotency_key,
    'TC_ORDER_' || replace(v_order.id::text, '-', '')
  );

  UPDATE public.orders
  SET central_one_idempotency_key = v_key,
      central_one_status = 'submitting',
      central_one_submitted_at = now(),
      central_one_checked_at = now(),
      central_one_error_code = NULL,
      central_one_error_message = NULL
  WHERE id = p_order_id;

  INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, p_order_id, v_event.device_id,
    'central_one_claimed', 'scheduled_server_dispatch',
    jsonb_build_object('bank_code', 'BANDEC', 'idempotency_key', v_key)
  );

  RETURN jsonb_build_object(
    'claim_status', 'claimed',
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'provider_product_id', v_product.provider_product_id,
    'provider_region', v_product.provider_region,
    'provider_target_fields', v_product.provider_target_fields,
    'provider_target_schema', v_product.provider_target_schema,
    'player_id', v_order.player_id,
    'order_price', v_order.price,
    'payment_method', v_order.payment_method,
    'idempotency_key', v_key
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_order_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.status <> 'payment_review'
     OR NEW.payment_source <> 'direct'
     OR NEW.payment_method <> 'Saldo móvil'
     OR NEW.payment_sender_phone IS NULL
          OR NEW.proof_path IS NULL
     OR NEW.player_id_validated IS DISTINCT FROM true THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.ete_cubacel_events e
    WHERE e.status = 'pending'
      AND e.posted_at BETWEEN NEW.created_at - interval '6 minutes'
                          AND NEW.created_at + interval '6 minutes'
      AND e.amount = round(NEW.price, 2)
      AND NEW.payment_reported_amount IS NULL
      AND e.sender_phone = (
        CASE
          WHEN length(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      )
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.ete_cubacel_reconcile_event(v_event_id);
  END LOOP;

  RETURN NEW;
END;
$function$;



DO $migration$

BEGIN

  IF to_regprocedure('private.submit_payment_proof(uuid,text,text,text,numeric)') IS NOT NULL THEN

    EXECUTE $sql$

CREATE OR REPLACE FUNCTION private.submit_payment_proof(p_order_id uuid, p_proof_path text, p_reference text, p_sender_phone text, p_reported_amount numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_order public.orders%rowtype;
  v_reference text := upper(nullif(regexp_replace(trim(coalesce(p_reference,'')), '[[:space:]]+', '', 'g'), ''));
  v_phone text := regexp_replace(trim(coalesce(p_sender_phone,'')), '[^0-9+]', '', 'g');
  v_phone_digits text := regexp_replace(coalesce(p_sender_phone,''), '[^0-9]', '', 'g');
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión para enviar el comprobante.';
  END IF;
  IF p_order_id IS NULL OR p_proof_path IS NULL THEN
    RAISE EXCEPTION 'Faltan datos del comprobante.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos ese pedido en tu cuenta.';
  END IF;
  IF v_order.payment_source <> 'direct' THEN
    RAISE EXCEPTION 'Este pedido no admite comprobantes externos.';
  END IF;
  IF v_order.status <> 'pending' OR v_order.proof_path IS NOT NULL THEN
    RAISE EXCEPTION 'El pedido ya fue enviado a verificación y no admite más cambios. Contacta con la tienda si necesitas ayuda.';
  END IF;

  IF v_order.payment_method = 'Saldo móvil' THEN
    IF v_phone_digits !~ '^[0-9]{8,15}$' OR v_phone !~ '^[+]?[0-9]{8,15}$' THEN
      RAISE EXCEPTION 'Escribe un número móvil válido desde el que realizaste el pago.';
    END IF;
  ELSIF v_order.payment_method = 'Transferencia CUP'
     AND nullif(btrim(coalesce(p_sender_phone, '')), '') IS NOT NULL THEN
    IF v_phone_digits !~ '^[0-9]{8,15}$' OR v_phone !~ '^[+]?[0-9]{8,15}$' THEN
      RAISE EXCEPTION 'Si indicas un móvil de contacto para Transferencia CUP, debe ser un número válido.';
    END IF;
  END IF;

  IF v_order.payment_method = 'Transferencia CUP' THEN
    IF v_reference IS NULL OR length(v_reference) < 3 OR length(v_reference) > 100 THEN
      RAISE EXCEPTION 'Escribe el número de transacción bancaria.';
    END IF;
    IF p_reported_amount IS NOT NULL THEN
      RAISE EXCEPTION 'No envíes un importe manual para la transferencia bancaria.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('castle-payment-reference:CUP:' || v_reference, 0));
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id <> p_order_id
        AND o.payment_method = 'Transferencia CUP'
        AND upper(regexp_replace(coalesce(o.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese número de transferencia ya fue utilizado en otro pedido.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'Transferencia CUP'
        AND upper(regexp_replace(coalesce(d.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
    ) THEN
      RAISE EXCEPTION 'Ese número de transferencia ya fue utilizado en un depósito de wallet.';
    END IF;

  ELSIF v_order.payment_method = 'Saldo móvil' THEN
    -- ETECSA reception is checked against the expected package price and sender SMS.
    -- The customer's duplicate amount field is no longer required.
    IF v_reference IS NOT NULL THEN
      RAISE EXCEPTION 'El saldo móvil no utiliza número de transferencia. Envía el teléfono remitente y la captura de confirmación.';
    END IF;

  ELSIF v_order.payment_method = 'USDT' THEN
    IF v_reference IS NULL OR v_reference !~ '^[A-Fa-f0-9]{64}$' THEN
      RAISE EXCEPTION 'Escribe el hash/TxID válido de 64 caracteres hexadecimales.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('castle-payment-reference:USDT:' || lower(v_reference), 0));
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id <> p_order_id
        AND o.payment_method = 'USDT'
        AND lower(coalesce(o.payment_reference,'')) = lower(v_reference)
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID USDT ya fue utilizado en otro pedido.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'USDT'
        AND lower(coalesce(d.txid,'')) = lower(v_reference)
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID ya fue utilizado en un depósito de wallet.';
    END IF;
  ELSE
    RAISE EXCEPTION 'Este método de pago todavía no admite comprobantes.';
  END IF;

  IF p_proof_path !~ ('^' || v_uid::text || '/' || p_order_id::text || '/[a-f0-9-]{36}[.](jpg|jpeg|png|webp)$') THEN
    RAISE EXCEPTION 'La ruta del comprobante no es válida.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects so
    WHERE so.bucket_id = 'payment-proofs'
      AND so.name = p_proof_path
  ) THEN
    RAISE EXCEPTION 'No encontramos la imagen subida. Inténtalo de nuevo.';
  END IF;

  UPDATE public.orders
  SET proof_path = p_proof_path,
      payment_reference = CASE
        WHEN v_order.payment_method IN ('Transferencia CUP','USDT') THEN v_reference
        ELSE NULL
      END,
      payment_sender_phone = CASE
        WHEN v_order.payment_method = 'USDT' THEN NULL
        ELSE nullif(v_phone,'')
      END,
      payment_reported_amount = NULL,
      status = 'payment_review'
  WHERE id = p_order_id
    AND user_id = v_uid
    AND status = 'pending'
    AND proof_path IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió de estado y ya no admite cambios.';
  END IF;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'status', 'payment_review'
  );
END;
$function$;

    $sql$;

  END IF;

  IF to_regprocedure('public.guard_order_status_update()') IS NOT NULL THEN

    EXECUTE $sql$

CREATE OR REPLACE FUNCTION public.guard_order_status_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_sender_digits text;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.payment_source = 'direct'
       AND NEW.status IN ('payment_review','processing','completed') THEN
      IF NEW.proof_path IS NULL
         OR NOT EXISTS (
           SELECT 1
           FROM storage.objects so
           WHERE so.bucket_id = 'payment-proofs'
             AND so.name = NEW.proof_path
         ) THEN
        RAISE EXCEPTION 'Este pedido no puede avanzar: falta la captura recibida por el servidor.';
      END IF;
    END IF;

    IF OLD.payment_source = 'direct'
       AND NEW.status IN ('payment_review','processing','completed') THEN
      v_sender_digits := regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g');

      IF NEW.payment_method = 'Transferencia CUP' THEN
        IF NEW.payment_reference IS NULL
           OR length(btrim(NEW.payment_reference)) < 3
           OR length(btrim(NEW.payment_reference)) > 100
           OR (
             nullif(btrim(coalesce(NEW.payment_sender_phone, '')), '') IS NOT NULL
             AND v_sender_digits !~ '^53[56][0-9]{7}$'
           )
           OR NEW.payment_reported_amount IS NOT NULL THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el número de transacción y el importe correcto.';
        END IF;

      ELSIF NEW.payment_method = 'Saldo móvil' THEN
        IF NEW.payment_reference IS NOT NULL
           OR v_sender_digits !~ '^53[56][0-9]{7}$'
           OR (
             NEW.payment_reported_amount IS NOT NULL
             AND NEW.payment_reported_amount IS DISTINCT FROM OLD.payment_reported_amount
           ) THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el móvil remitente y adjunta la captura del pago.';
        END IF;

      ELSIF NEW.payment_method = 'USDT' THEN
        IF NEW.payment_reference IS NULL
           OR NEW.payment_reference !~ '^[A-Fa-f0-9]{64}$'
           OR (
             NEW.payment_reported_amount IS NOT NULL
             AND NEW.payment_reported_amount IS DISTINCT FROM OLD.payment_reported_amount
           )
           OR nullif(btrim(coalesce(NEW.payment_sender_phone,'')), '') IS NOT NULL THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el TxID y adjunta la captura del envío USDT.';
        END IF;

      ELSE
        RAISE EXCEPTION 'Este método de pago no admite revisión de comprobantes.';
      END IF;
    END IF;

    IF OLD.payment_source = 'direct'
       AND OLD.status = 'payment_review'
       AND NEW.status = 'processing'
       AND NEW.paid_at IS NULL THEN
      NEW.paid_at := now();
    END IF;

    IF OLD.payment_source = 'wallet'
       AND NEW.status = 'processing'
       AND NEW.paid_at IS NULL THEN
      NEW.paid_at := now();
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

    $sql$;

  END IF;

END;

$migration$;