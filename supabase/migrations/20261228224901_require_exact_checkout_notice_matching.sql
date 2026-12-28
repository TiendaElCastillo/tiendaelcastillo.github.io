-- Exact alignment of checkout-required fields and incoming signed payment notices.

-- ETECSA: one distinct SMS event is one distinct payment; SMS replays are deduplicated by fingerprint and nonce.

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
  v_sender_phone_national text;
  v_other_order_id uuid;
  v_other_created_at timestamptz;
  v_other_order_code text;
  v_duplicate_event_id uuid;
  v_primary_order_id uuid;
  v_duplicate_order_id uuid;
  v_primary_order_code text;
  v_duplicate_order_code text;
  v_duplicate_reason text;
  v_wallet_duplicate boolean := false;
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
     AND coalesce(v_order.payment_submethod,'transfermovil') = 'transfermovil' THEN
    IF v_phone_digits !~ '^53[56][0-9]{7}$' OR v_phone !~ '^\\+?53[56][0-9]{7}$' THEN
      RAISE EXCEPTION 'Escribe el móvil cubano desde el que realizaste la transferencia por Transfermóvil.';
    END IF;
  ELSIF v_order.payment_method = 'Transferencia CUP'
     AND coalesce(v_order.payment_submethod,'transfermovil') <> 'transfermovil'
     AND nullif(btrim(coalesce(p_sender_phone,'')),'') IS NOT NULL THEN
    RAISE EXCEPTION 'Este submétodo CUP no utiliza un teléfono de origen.';
  END IF;

  IF v_order.payment_method = 'Transferencia CUP' THEN
    IF coalesce(v_order.payment_submethod,'transfermovil') NOT IN ('transfermovil','enzona','mitransfer','banca_remota') THEN
      RAISE EXCEPTION 'Selecciona un submétodo CUP válido.';
    END IF;
    IF coalesce(v_order.payment_submethod,'transfermovil') IN ('transfermovil','enzona')
       AND (v_reference IS NULL OR v_reference !~ '^[A-Z0-9]{8,32}$') THEN
      RAISE EXCEPTION 'Escribe el número de operación válido de Transfermóvil o EnZona.';
    END IF;
    IF coalesce(v_order.payment_submethod,'transfermovil') = 'mitransfer'
       AND (v_reference IS NULL OR length(v_reference)<3 OR length(v_reference)>100) THEN
      RAISE EXCEPTION 'El número de transferencia MiTransfer es obligatorio.';
    END IF;
    IF coalesce(v_order.payment_submethod,'transfermovil') = 'banca_remota'
       AND v_reference IS NOT NULL THEN
      RAISE EXCEPTION 'iPhone no solicita número de transferencia.';
    END IF;
    IF p_reported_amount IS NOT NULL THEN
      RAISE EXCEPTION 'No envíes un importe manual para la transferencia CUP.';
    END IF;

    IF v_reference IS NOT NULL THEN
      PERFORM pg_advisory_xact_lock(
        hashtextextended(
          'castle-payment-reference:CUP:' ||
          coalesce(v_order.payment_submethod,'transfermovil') || ':' || v_reference,
          0
        )
      );

      IF coalesce(v_order.payment_submethod,'transfermovil') = 'transfermovil' THEN
        SELECT
          o.id,
          o.created_at,
          o.order_code,
          e.id
        INTO
          v_other_order_id,
          v_other_created_at,
          v_other_order_code,
          v_duplicate_event_id
        FROM public.orders o
        LEFT JOIN private.transfer_cup_events e
          ON e.candidate_order_id = o.id
         AND e.status = 'matched'
        WHERE o.id <> p_order_id
          AND o.payment_method = 'Transferencia CUP'
          AND coalesce(o.payment_submethod,'transfermovil') = 'transfermovil'
          AND upper(regexp_replace(coalesce(o.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
          AND o.status IN ('pending','payment_review','processing','completed','rejected')
          AND o.payment_duplicate_reason IS NULL
          AND o.payment_duplicate_of_order_id IS NULL
          AND (
            (
              e.id IS NOT NULL
              AND e.posted_at BETWEEN v_order.created_at - interval '60 minutes'
                                   AND v_order.created_at + interval '60 minutes'
            )
            OR (
              e.id IS NULL
              AND o.created_at BETWEEN v_order.created_at - interval '60 minutes'
                                   AND v_order.created_at + interval '60 minutes'
            )
          )
        ORDER BY o.created_at ASC, o.id ASC
        LIMIT 1;
      ELSE
        SELECT o.id, o.created_at, o.order_code, NULL::uuid
        INTO v_other_order_id, v_other_created_at, v_other_order_code, v_duplicate_event_id
        FROM public.orders o
        WHERE o.id <> p_order_id
          AND o.payment_method = 'Transferencia CUP'
          AND coalesce(o.payment_submethod,'transfermovil') = coalesce(v_order.payment_submethod,'transfermovil')
          AND upper(regexp_replace(coalesce(o.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
          AND o.status IN ('pending','payment_review','processing','completed','rejected')
          AND o.payment_duplicate_reason IS NULL
          AND o.payment_duplicate_of_order_id IS NULL
        ORDER BY o.created_at ASC, o.id ASC
        LIMIT 1;
      END IF;

      IF v_other_order_id IS NOT NULL THEN
        IF v_order.created_at <= v_other_created_at THEN
          v_primary_order_id := p_order_id;
          v_duplicate_order_id := v_other_order_id;
          v_primary_order_code := v_order.order_code;
          v_duplicate_order_code := v_other_order_code;
        ELSE
          v_primary_order_id := v_other_order_id;
          v_duplicate_order_id := p_order_id;
          v_primary_order_code := v_other_order_code;
          v_duplicate_order_code := v_order.order_code;
        END IF;
        v_duplicate_reason := 'transfer_reference_reused';
      END IF;

      IF EXISTS (
        SELECT 1 FROM public.wallet_deposits d
        WHERE d.payment_method = 'Transferencia CUP'
          AND upper(regexp_replace(coalesce(d.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
      ) THEN
        IF v_duplicate_reason IS NULL THEN
          v_duplicate_reason := 'reference_already_used_in_wallet_deposit';
          v_duplicate_order_id := p_order_id;
          v_primary_order_id := NULL;
          v_duplicate_order_code := v_order.order_code;
          v_duplicate_event_id := NULL;
        END IF;
        v_wallet_duplicate := true;
      END IF;
    END IF;

  ELSIF v_order.payment_method = 'Saldo móvil' THEN
    -- Match the submitted payer phone and expected amount to one signed ETECSA event.
    -- A distinct SMS can represent a second independent payment.
    IF v_reference IS NOT NULL THEN
      RAISE EXCEPTION 'El saldo móvil no utiliza número de transferencia. Envía el teléfono remitente y la captura de confirmación.';
    END IF;

  ELSIF v_order.payment_method = 'USDT' THEN
    IF v_reference IS NULL OR v_reference !~ '^[A-Fa-f0-9]{64}$' THEN
      RAISE EXCEPTION 'Escribe el hash/TxID válido de 64 caracteres hexadecimales.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('castle-payment-reference:USDT:' || lower(v_reference), 0));

    SELECT o.id, o.created_at, o.order_code
    INTO v_other_order_id, v_other_created_at, v_other_order_code
    FROM public.orders o
    WHERE o.id <> p_order_id
      AND o.payment_method = 'USDT'
      AND lower(coalesce(o.payment_reference,'')) = lower(v_reference)
      AND o.status IN ('pending','payment_review','processing','completed','rejected')
      AND o.payment_duplicate_reason IS NULL
      AND o.payment_duplicate_of_order_id IS NULL
    ORDER BY o.created_at ASC, o.id ASC
    LIMIT 1;

    IF v_other_order_id IS NOT NULL THEN
      IF v_order.created_at <= v_other_created_at THEN
        v_primary_order_id := p_order_id;
        v_duplicate_order_id := v_other_order_id;
        v_primary_order_code := v_order.order_code;
        v_duplicate_order_code := v_other_order_code;
      ELSE
        v_primary_order_id := v_other_order_id;
        v_duplicate_order_id := p_order_id;
        v_primary_order_code := v_other_order_code;
        v_duplicate_order_code := v_order.order_code;
      END IF;
      v_duplicate_reason := 'usdt_txid_reused';
    END IF;

    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'USDT'
        AND lower(coalesce(d.txid,'')) = lower(v_reference)
    ) THEN
      IF v_duplicate_reason IS NULL THEN
        v_duplicate_reason := 'usdt_txid_already_used_in_wallet_deposit';
        v_duplicate_order_id := p_order_id;
        v_primary_order_id := NULL;
        v_duplicate_order_code := v_order.order_code;
      END IF;
      v_wallet_duplicate := true;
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

  -- When the older order already exists, mark the later open order before its
  -- trigger runs. If the current order is older, it remains the only automatic
  -- candidate and the later one is flagged for the admin.
  IF v_duplicate_order_id IS NOT NULL
     AND v_duplicate_order_id <> p_order_id
     AND v_primary_order_id IS NOT NULL THEN
    UPDATE public.orders
    SET payment_duplicate_of_order_id = v_primary_order_id,
        payment_duplicate_reason = coalesce(payment_duplicate_reason, v_duplicate_reason)
    WHERE id = v_duplicate_order_id
      AND payment_duplicate_of_order_id IS NULL
      AND payment_duplicate_reason IS NULL
      AND status IN ('pending','payment_review');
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
      payment_duplicate_of_order_id = CASE
        WHEN v_duplicate_order_id = p_order_id THEN v_primary_order_id
        ELSE payment_duplicate_of_order_id
      END,
      payment_duplicate_reason = CASE
        WHEN v_duplicate_order_id = p_order_id OR v_wallet_duplicate THEN v_duplicate_reason
        ELSE payment_duplicate_reason
      END,
      status = 'payment_review'
  WHERE id = p_order_id
    AND user_id = v_uid
    AND status = 'pending'
    AND proof_path IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió de estado y ya no admite cambios.';
  END IF;

  IF v_duplicate_reason IS NOT NULL THEN
    IF v_primary_order_id IS NOT NULL AND v_primary_order_code IS NULL THEN
      SELECT order_code INTO v_primary_order_code
      FROM public.orders WHERE id = v_primary_order_id;
    END IF;
    IF v_duplicate_order_id IS NOT NULL AND v_duplicate_order_code IS NULL THEN
      SELECT order_code INTO v_duplicate_order_code
      FROM public.orders WHERE id = v_duplicate_order_id;
    END IF;

    PERFORM private.record_payment_duplicate_alert(
      'proof-duplicate:' || v_duplicate_reason || ':' ||
        coalesce(v_primary_order_id::text,'none') || ':' ||
        coalesce(v_duplicate_order_id::text,'none'),
      'payment_proof_duplicate',
      v_duplicate_event_id,
      v_primary_order_id,
      v_duplicate_order_id,
      'Pago o comprobante repetido: revisión requerida',
      'La referencia o el aviso de pago coincide con otro registro. Pedido original: ' ||
        coalesce(v_primary_order_code,'sin pedido asociado') ||
        '. Pedido que requiere revisión: ' ||
        coalesce(v_duplicate_order_code,v_order.order_code) ||
        '. No se acreditará automáticamente el segundo pedido. Revisa ambos comprobantes en el panel.',
      jsonb_build_object(
        'reason', v_duplicate_reason,
        'payment_method', v_order.payment_method,
        'payment_submethod', v_order.payment_submethod,
        'reference_suffix', CASE WHEN v_reference IS NULL THEN NULL ELSE right(v_reference,4) END,
        'wallet_duplicate', v_wallet_duplicate
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'status', 'payment_review',
    'duplicate_payment', v_duplicate_reason IS NOT NULL,
    'manual_review_required', v_duplicate_reason IS NOT NULL,
    'duplicate_of_order_id', CASE WHEN v_duplicate_order_id = p_order_id THEN v_primary_order_id ELSE NULL END
  );
END;
$function$;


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
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes';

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
        AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                             AND v_event.posted_at + interval '60 minutes'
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
      'window_minutes', 60,
      'same_account_candidates', v_count
    )
  );

  RETURN jsonb_build_object('status','matched','order_id',v_order.id);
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
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes';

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
      AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                           AND v_event.posted_at + interval '60 minutes';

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
        AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                             AND v_event.posted_at + interval '60 minutes'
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
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 3600 THEN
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
        AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                             AND v_event.posted_at + interval '60 minutes'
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
$function$;
