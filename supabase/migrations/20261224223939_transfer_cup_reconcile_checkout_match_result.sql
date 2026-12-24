-- Ensure PAGOxMOVIL always reconciles against the current BANDEC checkout card first.

-- Return the real credit verification state to the Android reader/admin UI.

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

  IF v_event.sender_phone IS NULL THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_missing_sender_phone',
        match_reason = 'PAGOxMOVIL_notice_did_not_include_sender_phone'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_manual_review', 'sender_phone_missing');
    RETURN jsonb_build_object('status', 'manual_review_missing_sender_phone');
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
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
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
     OR v_order_phone IS DISTINCT FROM v_event.sender_phone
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
      match_reason = 'bandec_exact_recipient_amount_reference_and_sender_match'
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
    'bandec_exact_recipient_amount_reference_and_sender_match',
    jsonb_build_object(
      'bank_code', 'BANDEC',
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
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

CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.transfer_cup_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
  v_reference text;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  v_reference := upper(coalesce(p_transaction_reference,''));
  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_amount IS NULL OR p_amount <= 0 OR round(p_amount,2) <> p_amount
     OR p_currency IS DISTINCT FROM 'CUP'
     OR (p_sender_phone IS NOT NULL AND p_sender_phone !~ '^[56][0-9]{7}$')
     OR p_recipient_account_hash IS NULL OR p_recipient_account_hash !~ '^[a-f0-9]{64}$'
     OR p_recipient_account_last4 IS NULL OR p_recipient_account_last4 !~ '^[0-9]{4}$'
     OR v_reference !~ '^[A-Z0-9]{8,32}$'
     OR p_operation_date IS NULL
     OR p_package_name IS NULL
     OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
     OR p_message_time_ms IS NULL OR p_message_time_ms <= 0
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento PAGOxMOVIL contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'El lector no está emparejado o fue revocado.'; END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  INSERT INTO private.transfer_cup_events(
    device_id, fingerprint, source_sender, amount, currency, sender_phone,
    recipient_account_hash, recipient_account_last4, transaction_reference,
    operation_date, package_name, message_time_ms, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP',
    p_sender_phone, p_recipient_account_hash, p_recipient_account_last4,
    v_reference, p_operation_date, p_package_name, p_message_time_ms, p_posted_at
  )
  ON CONFLICT DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.transfer_cup_events
    WHERE fingerprint = p_fingerprint
       OR (
         recipient_account_hash = p_recipient_account_hash
         AND transaction_reference = v_reference
       )
    ORDER BY CASE WHEN fingerprint = p_fingerprint THEN 0 ELSE 1 END
    LIMIT 1;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La transferencia ya fue registrada con una referencia incompatible.';
    END IF;
    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'event_id', v_event.id,
      'status', v_event.status,
      'credit_verified', v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.transfer_cup_reconcile_event(v_event.id);

  INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
  VALUES (
    v_event.id, p_device_id, 'transfer_notification_received',
    coalesce(v_reconcile->>'status','pending')
  );

  RETURN jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'event_id', v_event.id,
    'status', v_reconcile->>'status',
    'reason', v_reconcile->>'reason',
    'credit_verified', coalesce((v_reconcile->>'credit_verified')::boolean, false)
  );
END;
$function$;