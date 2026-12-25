-- Deterministic payment matching for duplicate checkout attempts and delayed notifications.
-- One bank event can credit only the oldest matching order. A pending event is
-- retained when that oldest order still needs its proof/player validation.
-- ETECSA notifications are matched within a bounded 60-minute window because
-- the SMS body has no trustworthy transaction timestamp; events outside that
-- window remain pending for manual review instead of being force-matched.

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.ete_cubacel_events%rowtype;
  v_order public.orders%rowtype;
  v_candidate_id uuid;
  v_count integer := 0;
  v_phone_digits text;
BEGIN
  SELECT * INTO v_event
  FROM private.ete_cubacel_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evento ETECSA no encontrado.';
  END IF;

  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object('status', v_event.status, 'order_id', v_event.matched_order_id);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices
    WHERE id = v_event.device_id AND status = 'active'
  ) THEN
    UPDATE private.ete_cubacel_events
    SET status = 'rejected', match_reason = 'device_revoked_before_match'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_rejected', 'device_revoked_before_match');
    RETURN jsonb_build_object('status', 'rejected', 'reason', 'device_revoked_before_match');
  END IF;

  SELECT count(*), (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Saldo móvil'
    AND o.payment_source = 'direct'
    AND round(o.price, 2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
    AND o.status IN ('pending', 'payment_review')
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status IS NOT DISTINCT FROM 'not_submitted';

  v_phone_digits := v_event.sender_phone;

  UPDATE private.ete_cubacel_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_candidate_id, v_event.device_id,
      'event_duplicate_candidates', 'oldest_created_order_selected',
      jsonb_build_object('candidate_count', v_count, 'selected_order_id', v_candidate_id)
    );
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'candidate_disappeared');
  END IF;

  IF v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status IS DISTINCT FROM 'not_submitted' THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_already_consumed'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_already_consumed');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_or_already_consumed');
  END IF;

  -- The customer may have created the order before uploading the proof.
  -- Keep the signed ETECSA event pending; the order trigger retries when it enters payment_review.
  IF v_order.status = 'pending' THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'order_not_yet_submitted'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_not_yet_submitted');
  END IF;

  IF v_order.status IS DISTINCT FROM 'payment_review' THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_not_eligible_status'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_status');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_status');
  END IF;

  IF v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs'
         AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'order_waiting_for_proof_or_player_validation'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_waiting_for_proof_or_player_validation');
  END IF;

  UPDATE public.orders
  SET status = 'processing',
      payment_confirmed_at = now(),
      payment_confirmed_by = NULL,
      paid_at = coalesce(paid_at, now()),
      payment_confirmation_source = 'ete_cubacel',
      payment_confirmation_event_id = p_event_id
  WHERE id = v_order.id
    AND status = 'payment_review'
    AND payment_confirmed_at IS NULL
    AND payment_confirmation_event_id IS NULL;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_changed_during_reconciliation'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_changed_during_reconciliation');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_changed_during_reconciliation');
  END IF;

  UPDATE private.ete_cubacel_events
  SET status = 'matched',
      matched_order_id = v_order.id,
      matched_at = now(),
      match_reason = 'unique_exact_match'
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento ETECSA de forma única.';
  END IF;

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed', 'unique_exact_match',
    jsonb_build_object(
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'posted_at', v_event.posted_at,
      'window_minutes', 60
    )
  );

  RETURN jsonb_build_object('status', 'matched', 'order_id', v_order.id);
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
      AND e.posted_at BETWEEN NEW.created_at - interval '60 minutes'
                          AND NEW.created_at + interval '60 minutes'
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

CREATE OR REPLACE FUNCTION public.claim_central_one_ete_cubacel_order(
  p_order_id uuid,
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_product public.products%rowtype;
  v_event private.ete_cubacel_events%rowtype;
  v_key text;
  v_target_schema_supported boolean := false;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No encontramos ese pedido.'; END IF;

  IF v_order.central_one_order_id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'claim_status','already_submitted',
      'provider_order_id',v_order.central_one_order_id,
      'reference_code',v_order.central_one_reference_code,
      'provider_status',v_order.central_one_status
    );
  END IF;

  SELECT * INTO v_event
  FROM private.ete_cubacel_events
  WHERE id = p_event_id
    AND status = 'matched'
    AND matched_order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND
     OR v_order.payment_confirmation_source IS DISTINCT FROM 'ete_cubacel'
     OR v_order.payment_confirmation_event_id IS DISTINCT FROM p_event_id
     OR v_order.payment_source IS DISTINCT FROM 'direct'
     OR v_order.payment_method IS DISTINCT FROM 'Saldo móvil'
     OR v_order.status <> 'processing'
     OR v_order.payment_confirmed_at IS NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NULL
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs'
         AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.provider_product_id IS NULL
     OR v_order.provider_region IS NULL THEN
    RAISE EXCEPTION 'El pago Cubacel no tiene una confirmación automática válida. No se enviará la recarga.';
  END IF;

  IF round(v_order.price, 2) IS DISTINCT FROM v_event.amount
     OR v_order.payment_reported_amount IS NOT NULL
     OR v_order.payment_sender_phone IS NULL
     OR (
       CASE
         WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
           AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
         THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
         ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
       END
     ) <> v_event.sender_phone
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 3600
     OR v_order.central_one_status NOT IN ('not_submitted','submitting','retryable','unknown') THEN
    RAISE EXCEPTION 'Los datos del pago o del pedido cambiaron. Se bloqueó el envío.';
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = v_order.product_id;
  IF NOT FOUND OR v_product.active IS DISTINCT FROM true
     OR v_product.provider_product_id IS DISTINCT FROM v_order.provider_product_id
     OR upper(coalesce(v_product.provider_region,'')) <> upper(coalesce(v_order.provider_region,''))
     OR coalesce(v_product.provider_validation_supported,false) IS DISTINCT FROM true
     OR lower(coalesce(v_product.provider_status,'')) <> 'active'
     OR v_product.provider_in_stock IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'El paquete ya no está habilitado o disponible en Central One.';
  END IF;

  IF lower(coalesce(v_product.game,'')) = 'mobile legends: bang bang'
     AND upper(coalesce(v_product.provider_region,'')) <> 'GLOBAL' THEN
    RAISE EXCEPTION 'Mobile Legends solo se vende en la región GLOBAL. Este pedido no se enviará.';
  END IF;

  IF lower(coalesce(v_product.game,'')) = 'mobile legends: bang bang' THEN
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

  IF coalesce(v_product.provider_requires_target,false) IS DISTINCT FROM true
     OR NOT v_target_schema_supported THEN
    RAISE EXCEPTION 'El formato de datos del jugador cambió. La recarga quedó bloqueada.';
  END IF;

  IF v_order.central_one_status = 'submitting'
     AND v_order.central_one_submitted_at > now() - interval '90 seconds' THEN
    RETURN jsonb_build_object('claim_status','in_progress');
  END IF;

  v_key := coalesce(
    v_order.central_one_idempotency_key,
    'EC_ORDER_' || replace(v_order.id::text, '-', '')
  );

  UPDATE public.orders
  SET central_one_idempotency_key = v_key,
      central_one_status = 'submitting',
      central_one_submitted_at = now(),
      central_one_checked_at = now(),
      central_one_error_code = NULL,
      central_one_error_message = NULL
  WHERE id = p_order_id;

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, p_order_id, v_event.device_id,
    'central_one_claimed', 'scheduled_server_dispatch',
    jsonb_build_object('idempotency_key', v_key)
  );

  RETURN jsonb_build_object(
    'claim_status','claimed',
    'order_id',v_order.id,
    'order_code',v_order.order_code,
    'provider_product_id',v_product.provider_product_id,
    'provider_region',v_product.provider_region,
    'provider_target_fields',v_product.provider_target_fields,
    'provider_target_schema',v_product.provider_target_schema,
    'player_id',v_order.player_id,
    'order_price',v_order.price,
    'payment_method',v_order.payment_method,
    'idempotency_key',v_key
  );
END;
$function$;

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

  SELECT count(*), (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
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
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_candidate_id, v_event.device_id,
      'event_duplicate_candidates', 'oldest_created_order_selected',
      jsonb_build_object('candidate_count', v_count, 'selected_order_id', v_candidate_id)
    );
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
