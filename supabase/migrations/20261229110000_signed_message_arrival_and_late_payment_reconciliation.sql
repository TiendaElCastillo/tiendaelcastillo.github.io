
ALTER TABLE private.ete_cubacel_events
  ADD COLUMN IF NOT EXISTS message_time_source text NOT NULL DEFAULT 'legacy_unknown';
ALTER TABLE private.transfer_cup_events
  ADD COLUMN IF NOT EXISTS message_time_source text NOT NULL DEFAULT 'legacy_unknown';

DO $constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.ete_cubacel_events'::regclass
      AND conname='ete_cubacel_message_time_source_check'
  ) THEN
    ALTER TABLE private.ete_cubacel_events
      ADD CONSTRAINT ete_cubacel_message_time_source_check
      CHECK (message_time_source IN ('messaging_style_arrival','notification_when','notification_posted','legacy_unknown'));
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.transfer_cup_events'::regclass
      AND conname='transfer_cup_message_time_source_check'
  ) THEN
    ALTER TABLE private.transfer_cup_events
      ADD CONSTRAINT transfer_cup_message_time_source_check
      CHECK (message_time_source IN ('messaging_style_arrival','notification_when','notification_posted','legacy_unknown'));
  END IF;
END;
$constraints$;

-- Only a MessagingStyle per-message timestamp is eligible for automatic Cubacel
-- reconciliation. Notification.when and notification post time are fallbacks
-- for diagnostics only and must never be treated as the SMS delivery time.
CREATE OR REPLACE FUNCTION private.ete_cubacel_arrival_match_at(
  p_message_time_ms bigint,
  p_message_time_source text,
  p_notification_posted_at timestamptz
)
RETURNS timestamptz
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT CASE
    WHEN p_message_time_source = 'messaging_style_arrival'
      AND p_message_time_ms > 0
      AND p_notification_posted_at IS NOT NULL
      AND to_timestamp(p_message_time_ms::double precision / 1000.0)
            <= p_notification_posted_at + interval '5 minutes'
      AND to_timestamp(p_message_time_ms::double precision / 1000.0)
            <= now() + interval '5 minutes'
    THEN to_timestamp(p_message_time_ms::double precision / 1000.0)
    ELSE NULL
  END;
$function$;

-- Transfermóvil's operation date is the bank-side time reference. Allow a
-- transaction just before midnight to be ordered during the six-hour window
-- after midnight, but require the exact reference, amount, recipient and payer
-- phone before any automatic credit can occur.
CREATE OR REPLACE FUNCTION private.transfer_cup_order_date_matches(
  p_order_created_at timestamptz,
  p_operation_date date
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(
    p_order_created_at IS NOT NULL
    AND p_operation_date IS NOT NULL
    AND p_operation_date <= (now() AT TIME ZONE 'America/Havana')::date
    AND p_order_created_at >=
      ((p_operation_date::timestamp - interval '6 hours') AT TIME ZONE 'America/Havana')
    AND p_order_created_at <
      ((p_operation_date::timestamp + interval '1 day 6 hours') AT TIME ZONE 'America/Havana'),
    false
  );
$function$;

REVOKE ALL ON FUNCTION private.ete_cubacel_arrival_match_at(bigint,text,timestamptz)
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.transfer_cup_order_date_matches(timestamptz,date)
  FROM PUBLIC, anon, authenticated;


CREATE OR REPLACE FUNCTION public.ete_cubacel_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_sender text, p_amount numeric, p_currency text, p_sender_phone text, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.ete_cubacel_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_sender IS DISTINCT FROM 'ETECSA'
     OR p_amount IS NULL OR p_amount <= 0 OR round(p_amount, 2) <> p_amount
     OR p_currency IS DISTINCT FROM 'CUP'
     OR p_sender_phone IS NULL OR p_sender_phone !~ '^[56][0-9]{7}$'
     OR p_package_name IS NULL
     OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
     OR p_message_time_ms IS NULL OR p_message_time_ms <= 0
     OR p_message_time_source IS NULL
     OR p_message_time_source NOT IN ('messaging_style_arrival','notification_when','notification_posted')
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento ETECSA contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Este lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  INSERT INTO private.ete_cubacel_events(
    device_id, fingerprint, sender, amount, currency, sender_phone,
    package_name, message_time_ms, message_time_source, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, p_sender, round(p_amount, 2), p_currency,
    p_sender_phone, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at
  )
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.ete_cubacel_events
    WHERE fingerprint = p_fingerprint;
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;
    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'event_id', v_event.id,
      'status', v_event.status
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.ete_cubacel_reconcile_event(v_event.id);

  INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason)
  VALUES (v_event.id, p_device_id, 'event_received', 'signed_device');

  RETURN jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'event_id', v_event.id,
    'status', v_reconcile->>'status',
    'reason', v_reconcile->>'reason'
  );
END;
$function$
;

REVOKE ALL ON FUNCTION public.ete_cubacel_ingest_event(uuid,uuid,text,text,numeric,text,text,text,bigint,text,timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_ingest_event(uuid,uuid,text,text,numeric,text,text,text,bigint,text,timestamptz) TO service_role;


CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.transfer_cup_events%rowtype;
  v_collision_event private.transfer_cup_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
  v_reference text;
  v_payload_compatible boolean;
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
     OR p_message_time_source IS NULL
     OR p_message_time_source NOT IN ('messaging_style_arrival','notification_when','notification_posted')
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento PAGOxMOVIL contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  -- First, an exact operation identity: a repost of the same SMS is idempotent.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE fingerprint = p_fingerprint
  FOR UPDATE;

  IF FOUND THEN
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_event.status = 'pending' THEN
      v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
    ELSE
      v_reconcile := jsonb_build_object(
        'status',v_event.status,
        'credit_verified',v_event.credit_verified_at IS NOT NULL
      );
    END IF;

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_signed_operation_fingerprint');

    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_reconcile->>'status',
      'reason',v_reconcile->>'reason',
      'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
    );
  END IF;

  -- Same recipient + operation date + transaction number is a collision domain.
  -- A different message time or payload is preserved as a conflict, never auto-matched.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE recipient_account_hash = p_recipient_account_hash
    AND operation_date = p_operation_date
    AND transaction_reference = v_reference
    AND status <> 'conflict'
  ORDER BY received_at ASC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    v_payload_compatible :=
      v_event.source_sender IS NOT DISTINCT FROM 'PAGOxMOVIL'
      AND v_event.amount IS NOT DISTINCT FROM round(p_amount,2)
      AND v_event.currency IS NOT DISTINCT FROM p_currency
      AND v_event.recipient_account_hash IS NOT DISTINCT FROM p_recipient_account_hash
      AND v_event.recipient_account_last4 IS NOT DISTINCT FROM p_recipient_account_last4
      AND v_event.transaction_reference IS NOT DISTINCT FROM v_reference
      AND v_event.operation_date IS NOT DISTINCT FROM p_operation_date
      AND v_event.message_time_source IS NOT DISTINCT FROM p_message_time_source
      AND v_event.sender_phone IS NOT DISTINCT FROM p_sender_phone
      AND v_event.package_name IS NOT DISTINCT FROM p_package_name
      AND v_event.message_time_ms IS NOT DISTINCT FROM p_message_time_ms;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_payload_compatible THEN
      IF v_event.status = 'pending' THEN
        v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
      ELSE
        v_reconcile := jsonb_build_object(
          'status',v_event.status,
          'credit_verified',v_event.credit_verified_at IS NOT NULL
        );
      END IF;

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
      VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_reference_date_and_signed_payload');

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_event.id,
        'status',v_reconcile->>'status',
        'reason',v_reconcile->>'reason',
        'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
      );
    END IF;

    INSERT INTO private.transfer_cup_events(
      device_id, fingerprint, source_sender, amount, currency, sender_phone,
      recipient_account_hash, recipient_account_last4, transaction_reference,
      operation_date, package_name, message_time_ms, message_time_source, posted_at, status, match_reason
    )
    VALUES (
      p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP', p_sender_phone,
      p_recipient_account_hash, p_recipient_account_last4, v_reference,
      p_operation_date, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at,
      'conflict', 'same_reference_date_different_signed_notification'
    )
    ON CONFLICT (fingerprint) DO NOTHING
    RETURNING * INTO v_collision_event;

    IF NOT FOUND THEN
      SELECT * INTO v_collision_event
      FROM private.transfer_cup_events
      WHERE fingerprint = p_fingerprint;
    END IF;

    IF v_collision_event.id IS NOT NULL THEN
      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        v_collision_event.id,
        p_device_id,
        'duplicate_reference_payload_conflict',
        'same_reference_and_operation_date_with_different_signed_notice',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'amount',round(p_amount,2),
          'currency',p_currency,
          'sender_phone',p_sender_phone,
          'recipient_account_last4',p_recipient_account_last4,
          'transaction_reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'message_time_ms',p_message_time_ms
        )
      );

      PERFORM private.record_payment_duplicate_alert(
        'pagoxmovil-reference-collision:' || v_collision_event.id::text,
        'pagoxmovil_reference_collision_same_day',
        v_collision_event.id,
        v_event.candidate_order_id,
        NULL,
        'Referencia PAGOxMOVIL repetida en la misma fecha',
        'Llegó otro aviso PAGOxMOVIL con el mismo número de operación y fecha, pero con datos u hora de mensaje diferentes. El nuevo aviso quedó bloqueado y no acreditará otra recarga. Revisa el evento y el pedido asociado.',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'incoming_amount',round(p_amount,2),
          'incoming_sender_phone',p_sender_phone,
          'incoming_message_time_ms',p_message_time_ms,
          'stored_message_time_ms',v_event.message_time_ms
        )
      );

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_collision_event.id,
        'status','conflict',
        'reason','same_reference_date_different_signed_notification',
        'credit_verified',false
      );
    END IF;

    RAISE EXCEPTION 'No se pudo guardar el aviso conflictivo PAGOxMOVIL.';
  END IF;

  INSERT INTO private.transfer_cup_events(
    device_id, fingerprint, source_sender, amount, currency, sender_phone,
    recipient_account_hash, recipient_account_last4, transaction_reference,
    operation_date, package_name, message_time_ms, message_time_source, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP',
    p_sender_phone, p_recipient_account_hash, p_recipient_account_last4,
    v_reference, p_operation_date, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at
  )
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.transfer_cup_events
    WHERE fingerprint = p_fingerprint
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'No se pudo recuperar el aviso PAGOxMOVIL duplicado.';
    END IF;

    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_event.status,
      'credit_verified',v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.transfer_cup_reconcile_event(v_event.id);

  INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
  VALUES (v_event.id, p_device_id, 'transfer_notification_received', coalesce(v_reconcile->>'status','pending'));

  RETURN jsonb_build_object(
    'accepted',true,
    'duplicate',false,
    'event_id',v_event.id,
    'status',v_reconcile->>'status',
    'reason',v_reconcile->>'reason',
    'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,false)
  );
END;
$function$
;

REVOKE ALL ON FUNCTION public.transfer_cup_ingest_event(uuid,uuid,text,numeric,text,text,text,text,text,date,text,bigint,text,timestamptz) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.transfer_cup_ingest_event(uuid,uuid,text,numeric,text,text,text,text,text,date,text,bigint,text,timestamptz) TO service_role;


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
  v_distinct_users integer := 0;
  v_payment_at timestamptz;
  v_duplicate record;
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

  v_payment_at := private.ete_cubacel_arrival_match_at(
    v_event.message_time_ms,
    v_event.message_time_source,
    v_event.posted_at
  );

  IF v_payment_at IS NULL THEN
    UPDATE private.ete_cubacel_events
    SET status = 'manual_review_untrusted_message_timestamp',
        match_reason = 'messaging_app_arrival_time_not_smsc_sent_time'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'messaging_app_arrival_time_not_smsc_sent_time',
      jsonb_build_object(
        'message_time_source',v_event.message_time_source,
        'notification_posted_at',v_event.posted_at
      )
    );
    RETURN jsonb_build_object(
      'status','manual_review_untrusted_message_timestamp',
      'reason','messaging_app_arrival_time_not_smsc_sent_time',
      'credit_verified',false
    );
  END IF;

  -- If an older unresolved order with the same sender and amount exists, a
  -- late-delivered SMS may belong to that order. Do not guess which purchase paid.
  IF EXISTS (
    SELECT 1
    FROM public.orders older
    WHERE older.payment_method = 'Saldo móvil'
      AND older.payment_source = 'direct'
      AND older.status IN ('pending','payment_review')
      AND older.payment_confirmation_source IS NULL
      AND older.payment_confirmation_event_id IS NULL
      AND older.payment_confirmation_transfer_event_id IS NULL
      AND older.payment_confirmed_at IS NULL
      AND older.payment_confirmed_by IS NULL
      AND older.paid_at IS NULL
      AND older.central_one_order_id IS NULL
      AND older.central_one_submitted_at IS NULL
      AND older.central_one_idempotency_key IS NULL
      AND older.central_one_status = 'not_submitted'
      AND round(older.price,2) = v_event.amount
      AND (
        CASE
          WHEN length(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      ) = v_event.sender_phone
      AND older.payment_duplicate_of_order_id IS NULL
      AND older.payment_duplicate_reason IS NULL
      AND older.created_at >= v_payment_at - interval '48 hours'
      AND older.created_at < v_payment_at - interval '60 minutes'
  ) THEN
    UPDATE private.ete_cubacel_events
    SET status = 'manual_review_possible_delayed_delivery',
        match_reason = 'older_unresolved_order_same_sender_and_amount'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'older_unresolved_order_same_sender_and_amount',
      jsonb_build_object(
        'message_arrival_at',v_payment_at,
        'notification_posted_at',v_event.posted_at,
        'lookback_hours',48
      )
    );
    RETURN jsonb_build_object(
      'status','manual_review_possible_delayed_delivery',
      'reason','older_unresolved_order_same_sender_and_amount',
      'credit_verified',false
    );
  END IF;

  -- Replays of the same SMS are handled by the event fingerprint and nonce.
  -- A distinct signed SMS is a separate payment even when amount and sender match.

  SELECT
    count(*)::integer,
    count(DISTINCT o.user_id)::integer,
    (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_distinct_users, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Saldo móvil'
    AND o.payment_source = 'direct'
    AND o.status IN ('pending','payment_review')
    AND o.payment_duplicate_of_order_id IS NULL
    AND o.payment_duplicate_reason IS NULL
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status = 'not_submitted'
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
    AND o.created_at BETWEEN v_payment_at - interval '60 minutes'
                         AND v_payment_at + interval '60 minutes';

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
    FOR v_duplicate IN
      SELECT o.id, o.order_code
      FROM public.orders o
      WHERE o.payment_method = 'Saldo móvil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
        AND o.payment_confirmation_source IS NULL
        AND o.payment_confirmation_event_id IS NULL
        AND o.payment_confirmation_transfer_event_id IS NULL
        AND o.payment_confirmed_at IS NULL
        AND o.payment_confirmed_by IS NULL
        AND o.paid_at IS NULL
        AND o.central_one_order_id IS NULL
        AND o.central_one_submitted_at IS NULL
        AND o.central_one_idempotency_key IS NULL
        AND o.central_one_status = 'not_submitted'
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
        AND o.created_at BETWEEN v_payment_at - interval '60 minutes'
                             AND v_payment_at + interval '60 minutes'
        AND o.id <> v_candidate_id
      ORDER BY o.created_at ASC, o.id ASC
    LOOP
      IF v_distinct_users > 1 THEN
        PERFORM private.record_payment_duplicate_alert(
          'ete-cross-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'ete_cubacel_cross_account_ambiguous',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Pago móvil coincidente entre cuentas distintas',
          'Un único SMS de ETECSA coincide con varios pedidos de cuentas web diferentes. No se acreditó ninguno automáticamente. Pedidos implicados: ' ||
            coalesce((SELECT order_code FROM public.orders WHERE id = v_candidate_id),'?') ||
            ' y ' || coalesce(v_duplicate.order_code,'?') ||
            '. Revisa las cuentas y comprobantes antes de confirmar.',
          jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users,'sender_phone',v_event.sender_phone,'amount',v_event.amount)
        );
      ELSE
        PERFORM private.record_payment_duplicate_alert(
          'ete-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'ete_cubacel_same_account_duplicate_orders',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Varios pedidos con los mismos datos de saldo móvil',
          'Un SMS de ETECSA coincide con varios pedidos de la misma cuenta web. Solo el pedido más antiguo podrá recibir este pago automáticamente. El pedido ' ||
            coalesce(v_duplicate.order_code,'?') ||
            ' queda pendiente de revisión administrativa y no recibirá este mismo pago.',
          jsonb_build_object('candidate_count',v_count,'sender_phone',v_event.sender_phone,'amount',v_event.amount)
        );
      END IF;
    END LOOP;

    IF v_distinct_users > 1 THEN
      UPDATE private.ete_cubacel_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_data_across_different_web_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_data_across_different_web_accounts',
        jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status','ambiguous',
        'reason','same_payment_data_across_different_web_accounts',
        'candidate_count',v_count,
        'credit_verified',false
      );
    END IF;
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','candidate_disappeared');
  END IF;

  IF v_order.status = 'pending' THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'earliest_same_account_order_waiting_for_proof_submission'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_same_account_order_waiting_for_proof_submission');
  END IF;

  IF v_order.status IS DISTINCT FROM 'payment_review'
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.payment_duplicate_of_order_id IS NOT NULL
     OR v_order.payment_duplicate_reason IS NOT NULL THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'earliest_order_waiting_for_valid_proof_or_player_check'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_order_waiting_for_valid_proof_or_player_check');
  END IF;

  -- Reserve the signed SMS before the order update. The order trigger then sees
  -- a non-pending event and cannot re-enter the same payment.
  UPDATE private.ete_cubacel_events
  SET status = 'matched',
      matched_order_id = v_order.id,
      matched_at = now(),
      match_reason = CASE WHEN v_count > 1
        THEN 'oldest_order_same_web_account_first_wins'
        ELSE 'unique_exact_match'
      END
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento ETECSA de forma única.';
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
    AND payment_confirmation_event_id IS NULL
    AND payment_duplicate_of_order_id IS NULL
    AND payment_duplicate_reason IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación ETECSA. Se revirtió toda la confirmación.';
  END IF;

  -- Other open orders remain eligible for a later, distinct ETECSA SMS.
  -- This matched event cannot be used twice because its status is no longer pending.

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed',
    CASE WHEN v_count > 1 THEN 'oldest_order_same_web_account_first_wins' ELSE 'unique_exact_match' END,
    jsonb_build_object(
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'posted_at', v_event.posted_at,
      'message_arrival_at', v_payment_at,
      'message_time_source', v_event.message_time_source,
      'window_minutes', 60,
      'same_account_candidates', v_count
    )
  );

  RETURN jsonb_build_object('status','matched','order_id',v_order.id);
END;
$function$
;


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
      AND private.ete_cubacel_arrival_match_at(e.message_time_ms, e.message_time_source, e.posted_at)
        BETWEEN NEW.created_at - interval '60 minutes'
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
$function$
;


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
  v_distinct_users integer := 0;
  v_current jsonb;
  v_order_phone text;
  v_order_reference text;
  v_duplicate record;
BEGIN
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evento de transferencia no encontrado.';
  END IF;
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
    RETURN jsonb_build_object('status','rejected','reason','device_revoked_before_match');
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
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'recipient_does_not_match_checkout',
      jsonb_build_object('account_last4',v_event.recipient_account_last4)
    );
    RETURN jsonb_build_object('status','manual_review_recipient_mismatch');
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
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'unknown_bandec_recipient',
      jsonb_build_object('account_last4',v_event.recipient_account_last4)
    );
    RETURN jsonb_build_object('status','manual_review_unknown_recipient');
  END IF;

  IF v_event.sender_phone IS NULL THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_missing_sender_phone',
        match_reason = 'checkout_requires_payer_phone_but_notice_does_not_include_it'
    WHERE id = p_event_id AND status = 'pending';

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review', 'payer_phone_missing_from_notice',
      jsonb_build_object(
        'amount_cup',v_event.amount,
        'reference_suffix',right(v_event.transaction_reference,4),
        'operation_date',v_event.operation_date
      )
    );

    PERFORM private.record_payment_duplicate_alert(
      'transfer-missing-payer-phone:' || p_event_id::text,
      'transfer_cup_missing_payer_phone',
      p_event_id, NULL, NULL,
      'PAGOxMOVIL sin móvil remitente: revisión manual',
      'El checkout exige el móvil remitente, pero el aviso PAGOxMOVIL no contiene ese dato. El evento se conservó; no se acreditó ningún pedido ni se enviará una recarga automática. Revisa la notificación bancaria y el comprobante.',
      jsonb_build_object(
        'amount_cup',v_event.amount,
        'reference_suffix',right(v_event.transaction_reference,4),
        'operation_date',v_event.operation_date,
        'recipient_account_last4',v_event.recipient_account_last4
      )
    );

    RETURN jsonb_build_object(
      'status','manual_review_missing_sender_phone',
      'reason','payer_phone_missing_from_notice',
      'credit_verified',false
    );
  END IF;

  SELECT
    count(*)::integer,
    count(DISTINCT o.user_id)::integer,
    (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_distinct_users, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Transferencia CUP'
    AND o.payment_submethod = 'transfermovil'
    AND o.payment_source = 'direct'
    AND o.status IN ('pending','payment_review')
    AND o.payment_duplicate_of_order_id IS NULL
    AND o.payment_duplicate_reason IS NULL
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status = 'not_submitted'
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
    AND round(coalesce(o.price,0),2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
    AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);

  UPDATE private.transfer_cup_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    SELECT count(*)::integer,
           (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
    INTO v_count, v_candidate_id
    FROM public.orders o
    WHERE o.payment_method = 'Transferencia CUP'
      AND o.payment_submethod = 'transfermovil'
      AND o.payment_source = 'direct'
      AND o.status IN ('pending','payment_review')
      AND o.payment_duplicate_of_order_id IS NULL
      AND o.payment_duplicate_reason IS NULL
      AND o.payment_confirmation_source IS NULL
      AND o.payment_confirmation_transfer_event_id IS NULL
      AND o.payment_confirmation_event_id IS NULL
      AND o.payment_confirmed_at IS NULL
      AND o.payment_confirmed_by IS NULL
      AND o.paid_at IS NULL
      AND o.central_one_order_id IS NULL
      AND o.central_one_submitted_at IS NULL
      AND o.central_one_idempotency_key IS NULL
      AND o.central_one_status = 'not_submitted'
      AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
      AND round(coalesce(o.price,0),2) = v_event.amount
      AND o.payment_reported_amount IS NULL
      AND (
        CASE
          WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      ) IS DISTINCT FROM v_event.sender_phone
      AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);

    IF v_count > 0 THEN
      UPDATE private.transfer_cup_events
      SET status = 'conflict', match_reason = 'payer_sender_phone_mismatch'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_candidate_id, v_event.device_id, 'event_manual_review',
        'payer_sender_phone_mismatch',
        jsonb_build_object(
          'amount_cup',v_event.amount,
          'reference_suffix',right(v_event.transaction_reference,4),
          'notice_sender_phone_last4',right(v_event.sender_phone,4),
          'order_code',(SELECT order_code FROM public.orders WHERE id=v_candidate_id)
        )
      );

      PERFORM private.record_payment_duplicate_alert(
        'transfer-payer-phone-mismatch:' || p_event_id::text,
        'transfer_cup_payer_phone_mismatch',
        p_event_id, v_candidate_id, NULL,
        'PAGOxMOVIL: el móvil remitente no coincide',
        'El aviso PAGOxMOVIL coincide en tarjeta receptora, importe y número de operación, pero el móvil remitente no coincide con el que el cliente escribió en el pedido ' ||
          coalesce((SELECT order_code FROM public.orders WHERE id=v_candidate_id),'?') ||
          '. No se acreditó el pedido ni se enviará una recarga. Revisa el comprobante y los datos manualmente.',
        jsonb_build_object(
          'order_id',v_candidate_id,
          'amount_cup',v_event.amount,
          'reference_suffix',right(v_event.transaction_reference,4),
          'notice_sender_phone_last4',right(v_event.sender_phone,4)
        )
      );

      RETURN jsonb_build_object('status','conflict','reason','payer_sender_phone_mismatch','credit_verified',false);
    END IF;

    UPDATE private.transfer_cup_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id AND status = 'pending';
    RETURN jsonb_build_object('status','pending','reason','no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    FOR v_duplicate IN
      SELECT o.id, o.order_code
      FROM public.orders o
      WHERE o.payment_method = 'Transferencia CUP'
        AND o.payment_submethod = 'transfermovil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
        AND o.payment_confirmation_source IS NULL
        AND o.payment_confirmation_transfer_event_id IS NULL
        AND o.payment_confirmation_event_id IS NULL
        AND o.payment_confirmed_at IS NULL
        AND o.payment_confirmed_by IS NULL
        AND o.paid_at IS NULL
        AND o.central_one_order_id IS NULL
        AND o.central_one_submitted_at IS NULL
        AND o.central_one_idempotency_key IS NULL
        AND o.central_one_status = 'not_submitted'
        AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
        AND round(coalesce(o.price,0),2) = v_event.amount
        AND o.payment_reported_amount IS NULL
        AND (
          CASE
            WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
              AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
            THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
            ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
          END
        ) = v_event.sender_phone
        AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date)
        AND o.id <> v_candidate_id
      ORDER BY o.created_at ASC, o.id ASC
    LOOP
      IF v_distinct_users > 1 THEN
        PERFORM private.record_payment_duplicate_alert(
          'transfer-cross-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'transfer_cup_cross_account_ambiguous',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Transferencia coincidente entre cuentas distintas',
          'Un único aviso PAGOxMOVIL coincide con varios pedidos de cuentas web diferentes. No se acreditó ninguno automáticamente. Pedidos implicados: ' ||
            coalesce((SELECT order_code FROM public.orders WHERE id = v_candidate_id),'?') ||
            ' y ' || coalesce(v_duplicate.order_code,'?') ||
            '. Revisa los datos antes de confirmar.',
          jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
        );
      ELSE
        PERFORM private.record_payment_duplicate_alert(
          'transfer-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'transfer_cup_same_account_duplicate_orders',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Varios pedidos usan los mismos datos de transferencia',
          'Un único aviso PAGOxMOVIL coincide con varios pedidos de la misma cuenta web. Solo el pedido más antiguo podrá recibir este pago automáticamente. El pedido ' ||
            coalesce(v_duplicate.order_code,'?') ||
            ' queda pendiente de revisión administrativa y no recibirá esta misma transferencia.',
          jsonb_build_object('candidate_count',v_count,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
        );
      END IF;
    END LOOP;

    IF v_distinct_users > 1 THEN
      UPDATE private.transfer_cup_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_data_across_different_web_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_data_across_different_web_accounts',
        jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status','ambiguous',
        'reason','same_payment_data_across_different_web_accounts',
        'candidate_count',v_count,
        'credit_verified',false
      );
    END IF;
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.transfer_cup_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','candidate_disappeared');
  END IF;

  v_order_reference := upper(regexp_replace(btrim(coalesce(v_order.payment_reference,'')), '[[:space:]]+', '', 'g'));
  v_order_phone := CASE
    WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
      AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
    THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
    ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
  END;

  IF v_order.status = 'pending' OR v_order.proof_path IS NULL
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     ) THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'earliest_order_waiting_for_proof_or_player_validation'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_order_waiting_for_proof_or_player_validation');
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
     OR v_order.payment_duplicate_of_order_id IS NOT NULL
     OR v_order.payment_duplicate_reason IS NOT NULL
     OR round(coalesce(v_order.price,0),2) IS DISTINCT FROM v_event.amount
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR v_event.sender_phone IS NULL
     OR v_order_phone IS DISTINCT FROM v_event.sender_phone
     OR NOT private.transfer_cup_order_date_matches(v_order.created_at,v_event.operation_date) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_payment_data_changed'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_payment_data_changed');
    RETURN jsonb_build_object('status','conflict','reason','order_not_eligible_or_payment_data_changed');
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
    RETURN jsonb_build_object('status','conflict','reason','order_already_linked_to_other_transfer_event');
  END IF;

  -- Reserve event first; all updates commit or roll back together.
  UPDATE private.transfer_cup_events
  SET status = 'matched',
      candidate_order_id = v_order.id,
      matched_at = now(),
      credit_verified_at = coalesce(credit_verified_at, now()),
      bank_credit_event_ref = v_event.transaction_reference,
      match_reason = 'bandec_exact_recipient_amount_reference_and_sender_phone_match'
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
    AND paid_at IS NULL
    AND payment_duplicate_of_order_id IS NULL
    AND payment_duplicate_reason IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación BANDEC. Se revirtió toda la confirmación.';
  END IF;

  IF v_count > 1 THEN
    FOR v_duplicate IN
      SELECT o.id
      FROM public.orders o
      WHERE o.payment_method = 'Transferencia CUP'
        AND o.payment_submethod = 'transfermovil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
        AND o.payment_confirmation_source IS NULL
        AND o.payment_confirmation_transfer_event_id IS NULL
        AND o.payment_confirmation_event_id IS NULL
        AND o.payment_confirmed_at IS NULL
        AND o.payment_confirmed_by IS NULL
        AND o.paid_at IS NULL
        AND o.central_one_order_id IS NULL
        AND o.central_one_submitted_at IS NULL
        AND o.central_one_idempotency_key IS NULL
        AND o.central_one_status = 'not_submitted'
        AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
        AND round(coalesce(o.price,0),2) = v_event.amount
        AND o.payment_reported_amount IS NULL
        AND (
          CASE
            WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
              AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
            THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
            ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
          END
        ) = v_event.sender_phone
        AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date)
        AND o.id <> v_candidate_id
    LOOP
      UPDATE public.orders
      SET payment_duplicate_of_order_id = v_candidate_id,
          payment_duplicate_reason = 'same_transfer_event_assigned_to_earliest_order'
      WHERE id = v_duplicate.id
        AND payment_duplicate_of_order_id IS NULL
        AND payment_duplicate_reason IS NULL
        AND status IN ('pending','payment_review');

      PERFORM private.record_payment_duplicate_alert(
        'transfer-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
        'transfer_cup_same_account_duplicate_orders',
        p_event_id,
        v_candidate_id,
        v_duplicate.id,
        'Varios pedidos usan los mismos datos de transferencia',
        'Un único aviso PAGOxMOVIL se asignó al pedido más antiguo de la cuenta. El pedido duplicado quedó apartado para revisión administrativa y no recibirá esta misma transferencia.',
        jsonb_build_object('candidate_count',v_count,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
      );
    END LOOP;
  END IF;

  INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed',
    'bandec_exact_recipient_amount_reference_and_sender_phone_match',
    jsonb_build_object(
      'bank_code','BANDEC',
      'amount_cup',v_event.amount,
      'sender_phone',v_event.sender_phone,
      'sender_phone_checked',true,
      'transaction_reference',v_event.transaction_reference,
      'recipient_account_last4',v_event.recipient_account_last4,
      'operation_date',v_event.operation_date,
      'posted_at',v_event.posted_at,
      'same_account_candidates',v_count
    )
  );

  RETURN jsonb_build_object(
    'status','matched',
    'order_id',v_order.id,
    'credit_verified',true
  );
END;
$function$
;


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
     OR NEW.payment_submethod IS DISTINCT FROM 'transfermovil'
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
      AND private.transfer_cup_order_date_matches(NEW.created_at,e.operation_date)
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.transfer_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$
;


CREATE OR REPLACE FUNCTION public.claim_central_one_ete_cubacel_order(p_order_id uuid, p_event_id uuid)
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
$function$
;


-- Signed heartbeat lets the installed reader verify production connectivity
-- even when its encrypted local payment queue is empty.
CREATE OR REPLACE FUNCTION public.ete_cubacel_device_heartbeat(
  p_device_id uuid,
  p_nonce uuid,
  p_fingerprint text,
  p_created_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_rows integer;
  v_now timestamptz := now();
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_created_at IS NULL
     OR abs(extract(epoch FROM (v_now - p_created_at))) > 300 THEN
    RAISE EXCEPTION 'La comprobación del lector no es válida o ha caducado.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RETURN jsonb_build_object(
      'ok',true,
      'active',true,
      'duplicate',true,
      'last_seen_at',v_device.last_seen_at
    );
  END IF;

  UPDATE private.ete_cubacel_devices
  SET last_seen_at = v_now
  WHERE id = p_device_id AND status = 'active';

  RETURN jsonb_build_object(
    'ok',true,
    'active',true,
    'duplicate',false,
    'last_seen_at',v_now
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz)
  TO service_role;
