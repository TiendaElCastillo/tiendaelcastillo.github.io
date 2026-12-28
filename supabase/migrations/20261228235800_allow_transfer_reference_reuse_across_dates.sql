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

      -- Transfermóvil references are scoped by the signed bank event's operation date.
      -- Do not reject a later checkout by comparing only the reference near midnight;
      -- transfer_cup_ingest_event deduplicates recipient + operation date + reference + payload,
      -- and a consumed event can only ever confirm one order.
      IF coalesce(v_order.payment_submethod,'transfermovil') <> 'transfermovil' THEN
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
      END IF;

      IF EXISTS (
        SELECT 1 FROM public.wallet_deposits d
        WHERE d.payment_method = 'Transferencia CUP'
          AND upper(regexp_replace(coalesce(d.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
          AND d.created_at BETWEEN v_order.created_at - interval '60 minutes'
                               AND v_order.created_at + interval '60 minutes'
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
$function$
;
