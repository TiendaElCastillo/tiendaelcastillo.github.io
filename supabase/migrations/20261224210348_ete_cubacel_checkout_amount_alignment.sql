-- Correctly follow the existing checkout: Saldo móvil keeps payment_reported_amount NULL; the canonical amount is orders.price.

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

  SELECT count(*), min(o.id::text)::uuid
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
    AND o.created_at BETWEEN v_event.posted_at - interval '6 minutes'
                         AND v_event.posted_at + interval '6 minutes';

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
    UPDATE private.ete_cubacel_events
    SET status = 'ambiguous', match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_ambiguous', 'multiple_exact_orders',
            jsonb_build_object('candidate_count', v_count));
    RETURN jsonb_build_object('status', 'ambiguous', 'candidate_count', v_count);
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'candidate_disappeared');
  END IF;

  IF v_order.status <> 'payment_review'
     OR v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status <> 'not_submitted' THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_already_consumed'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_already_consumed');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_or_already_consumed');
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
      'window_minutes', 6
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
     OR NEW.payment_reported_amount IS NULL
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
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 360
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

REVOKE ALL ON FUNCTION private.ete_cubacel_reconcile_event(uuid) FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION private.ete_cubacel_reconcile_order_trigger() FROM PUBLIC, anon, authenticated;