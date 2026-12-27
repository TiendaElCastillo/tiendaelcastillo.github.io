-- Fix ETECSA SMS replay guard: compare the latest available consumption
-- timestamp across payment_confirmed_at, paid_at and central_one_submitted_at.
-- Do not allow reuse when any later provider/payment timestamp is after the SMS.
BEGIN;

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

  -- A previously consumed order must block reuse of the same notification
  -- only when its payment/provider confirmation happened at or after this SMS.
  -- Older completed orders are not candidates for a later, independent payment.
  IF EXISTS (
    SELECT 1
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
      AND (
        o.payment_confirmation_source IS NOT NULL
        OR o.payment_confirmation_event_id IS NOT NULL
        OR o.payment_confirmed_at IS NOT NULL
        OR o.payment_confirmed_by IS NOT NULL
        OR o.paid_at IS NOT NULL
        OR o.central_one_order_id IS NOT NULL
        OR o.central_one_submitted_at IS NOT NULL
        OR o.central_one_idempotency_key IS NOT NULL
        OR o.central_one_status IS DISTINCT FROM 'not_submitted'
      )
      AND (
        greatest(o.payment_confirmed_at, o.paid_at, o.central_one_submitted_at) IS NULL
        OR greatest(o.payment_confirmed_at, o.paid_at, o.central_one_submitted_at) >= v_event.posted_at
      )
  ) THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict',
        match_reason = 'event_matches_previously_consumed_order'
    WHERE id = p_event_id
      AND status = 'pending';

    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_conflict',
      'event_matches_previously_consumed_order',
      jsonb_build_object('posted_at', v_event.posted_at)
    );

    RETURN jsonb_build_object(
      'status', 'conflict',
      'reason', 'event_matches_previously_consumed_order',
      'credit_verified', false
    );
  END IF;

  SELECT count(*), (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Saldo móvil'
    AND o.payment_source = 'direct'
    AND o.status IN ('pending', 'payment_review')
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_event_id IS NULL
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
;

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
    SET status = 'ambiguous',
        match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id
      AND status = 'pending';

    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_ambiguous',
      'multiple_exact_orders',
      jsonb_build_object('candidate_count', v_count)
    );

    RETURN jsonb_build_object(
      'status', 'ambiguous',
      'reason', 'multiple_exact_orders',
      'candidate_count', v_count,
      'credit_verified', false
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

COMMIT;
