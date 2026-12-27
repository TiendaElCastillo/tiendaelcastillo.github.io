-- Prevent a repeated PAGOxMOVIL reference from inheriting the verification
-- status of an earlier event when the signed transaction payload differs.
BEGIN;

CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(
  p_device_id uuid,
  p_nonce uuid,
  p_fingerprint text,
  p_amount numeric,
  p_currency text,
  p_sender_phone text,
  p_recipient_account_hash text,
  p_recipient_account_last4 text,
  p_transaction_reference text,
  p_operation_date date,
  p_package_name text,
  p_message_time_ms bigint,
  p_posted_at timestamptz
)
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
  v_payload_compatible boolean;
  v_phone_compatible boolean;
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
     OR p_package_name !~ '^[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+$'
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
    LIMIT 1
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'La transferencia ya fue registrada con una referencia incompatible.';
    END IF;

    v_phone_compatible :=
      v_event.sender_phone IS NULL
      OR p_sender_phone IS NULL
      OR v_event.sender_phone = p_sender_phone;

    v_payload_compatible :=
      v_event.source_sender IS NOT DISTINCT FROM 'PAGOxMOVIL'
      AND v_event.amount IS NOT DISTINCT FROM round(p_amount,2)
      AND v_event.currency IS NOT DISTINCT FROM p_currency
      AND v_event.recipient_account_hash IS NOT DISTINCT FROM p_recipient_account_hash
      AND v_event.recipient_account_last4 IS NOT DISTINCT FROM p_recipient_account_last4
      AND v_event.transaction_reference IS NOT DISTINCT FROM v_reference
      AND v_event.operation_date IS NOT DISTINCT FROM p_operation_date
      AND v_phone_compatible;

    UPDATE private.ete_cubacel_devices
    SET last_seen_at = now()
    WHERE id = p_device_id;

    IF NOT v_payload_compatible THEN
      INSERT INTO private.transfer_cup_audit(
        event_id, device_id, action, reason, details
      )
      VALUES (
        v_event.id,
        p_device_id,
        'duplicate_reference_payload_conflict',
        'same_transaction_reference_with_different_signed_payload',
        jsonb_build_object(
          'sender_matches', v_event.source_sender = 'PAGOxMOVIL',
          'amount_matches', v_event.amount = round(p_amount,2),
          'currency_matches', v_event.currency = p_currency,
          'recipient_matches', v_event.recipient_account_hash = p_recipient_account_hash,
          'last_four_matches', v_event.recipient_account_last4 = p_recipient_account_last4,
          'reference_matches', v_event.transaction_reference = v_reference,
          'operation_date_matches', v_event.operation_date = p_operation_date,
          'sender_phone_compatible', v_phone_compatible
        )
      );

      RETURN jsonb_build_object(
        'accepted', true,
        'duplicate', true,
        'event_id', v_event.id,
        'status', 'conflict',
        'reason', 'duplicate_reference_payload_conflict',
        'credit_verified', false
      );
    END IF;

    IF v_event.status = 'pending' THEN
      v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
    ELSE
      v_reconcile := jsonb_build_object(
        'status', v_event.status,
        'credit_verified', v_event.credit_verified_at IS NOT NULL
      );
    END IF;

    INSERT INTO private.transfer_cup_audit(
      event_id, device_id, action, reason
    )
    VALUES (
      v_event.id,
      p_device_id,
      'duplicate_notification_accepted',
      'same_reference_and_signed_payload'
    );

    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'event_id', v_event.id,
      'status', v_reconcile->>'status',
      'reason', v_reconcile->>'reason',
      'credit_verified', coalesce(
        (v_reconcile->>'credit_verified')::boolean,
        v_event.credit_verified_at IS NOT NULL
      )
    );
  END IF;

  UPDATE private.ete_cubacel_devices
  SET last_seen_at = now()
  WHERE id = p_device_id;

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

COMMIT;
