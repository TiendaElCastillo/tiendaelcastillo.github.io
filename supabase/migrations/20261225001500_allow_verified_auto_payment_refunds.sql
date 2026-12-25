-- Allow customer wallet refunds after a real Central One refund for both
-- administrator-confirmed and automatically reconciled external payments.
-- The provider refund flag remains mandatory; no wallet credit is issued just
-- because an order is marked failed/rejected/cancelled.

CREATE OR REPLACE FUNCTION public.refund_wallet_order_after_provider_refund(
  p_order_id uuid,
  p_provider_order_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_existing public.wallet_transactions%rowtype;
  v_refund_amount numeric(12,2);
  v_description text;
  v_direct_payment_verified boolean := false;
  v_order_phone text;
  v_reference text;
BEGIN
  IF current_user NOT IN ('service_role','postgres') THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_order_id IS NULL OR p_provider_order_id IS NULL THEN
    RAISE EXCEPTION 'Faltan los identificadores de la orden.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pedido local no encontrado.';
  END IF;

  IF v_order.central_one_order_id IS DISTINCT FROM p_provider_order_id THEN
    RAISE EXCEPTION 'La orden del proveedor no coincide con el pedido local.';
  END IF;

  IF v_order.central_one_status NOT IN ('failed','cancelled','rejected')
     OR v_order.status NOT IN ('failed','cancelled','rejected') THEN
    RAISE EXCEPTION 'El proveedor no ha confirmado un pedido fallido, cancelado o rechazado.';
  END IF;

  -- This exact provider-side confirmation is mandatory for every refund.
  IF coalesce(v_order.central_one_response->'refund'->>'refunded','false') <> 'true' THEN
    RAISE EXCEPTION 'Central One todavía no confirma la devolución.';
  END IF;

  IF v_order.payment_source = 'wallet'
     AND v_order.payment_method = 'Saldo de Tienda El Castillo' THEN
    IF NOT EXISTS (
      SELECT 1
      FROM public.wallet_transactions
      WHERE order_id = p_order_id
        AND user_id = v_order.user_id
        AND kind = 'purchase'
        AND currency = 'USD'
        AND amount = v_order.price
    ) THEN
      RAISE EXCEPTION 'No encontramos el débito original de la billetera; no se acreditó ninguna devolución.';
    END IF;

    v_refund_amount := v_order.price;
    v_description := 'Devolución automática: Central One confirmó el reembolso del pedido ' || v_order.order_code;

  ELSIF v_order.payment_source = 'direct'
        AND v_order.payment_method IN ('Transferencia CUP','Saldo móvil','USDT') THEN
    IF v_order.paid_at IS NULL
       OR v_order.payment_confirmed_at IS NULL
       OR v_order.proof_path IS NULL
       OR NOT EXISTS (
         SELECT 1
         FROM storage.objects proof
         WHERE proof.bucket_id = 'payment-proofs'
           AND proof.name = v_order.proof_path
       ) THEN
      RAISE EXCEPTION 'No se puede acreditar la devolución: el pago directo no conserva una captura almacenada y una confirmación verificable.';
    END IF;

    -- Legacy/manual confirmation remains valid only when the confirming
    -- account is still an administrator.
    v_direct_payment_verified :=
      v_order.payment_confirmed_by IS NOT NULL
      AND EXISTS (
        SELECT 1
        FROM public.profiles admin_profile
        WHERE admin_profile.id = v_order.payment_confirmed_by
          AND admin_profile.role = 'admin'
      );

    -- Automatic Cubacel confirmation: the order must point to the exact
    -- matched ETECSA event that names this order, amount and sender.
    IF NOT v_direct_payment_verified
       AND v_order.payment_confirmed_by IS NULL
       AND v_order.payment_method = 'Saldo móvil'
       AND v_order.payment_confirmation_source = 'ete_cubacel'
       AND v_order.payment_confirmation_event_id IS NOT NULL THEN
      v_order_phone := CASE
        WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
      END;

      v_direct_payment_verified := EXISTS (
        SELECT 1
        FROM private.ete_cubacel_events e
        WHERE e.id = v_order.payment_confirmation_event_id
          AND e.status = 'matched'
          AND e.matched_order_id = v_order.id
          AND e.amount = round(v_order.price, 2)
          AND e.currency = 'CUP'
          AND e.sender = 'ETECSA'
          AND e.sender_phone = v_order_phone
      );
    END IF;

    -- Automatic BANDEC confirmation: accept only the exact PAGOxMOVIL event
    -- linked to this order after the receiver, amount and reference were
    -- verified. Sender phone is rechecked when both sides supplied it.
    IF NOT v_direct_payment_verified
       AND v_order.payment_confirmed_by IS NULL
       AND v_order.payment_method = 'Transferencia CUP'
       AND v_order.payment_confirmation_source = 'transfermovil'
       AND v_order.payment_confirmation_transfer_event_id IS NOT NULL THEN
      v_order_phone := CASE
        WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
      END;
      v_reference := upper(regexp_replace(btrim(coalesce(v_order.payment_reference,'')), '[[:space:]]+', '', 'g'));

      v_direct_payment_verified := EXISTS (
        SELECT 1
        FROM private.transfer_cup_events e
        WHERE e.id = v_order.payment_confirmation_transfer_event_id
          AND e.status = 'matched'
          AND e.candidate_order_id = v_order.id
          AND e.credit_verified_at IS NOT NULL
          AND e.bank_credit_event_ref = e.transaction_reference
          AND e.transaction_reference = v_reference
          AND e.amount = round(v_order.price, 2)
          AND e.currency = 'CUP'
          AND e.source_sender = 'PAGOxMOVIL'
          AND (
            e.sender_phone IS NULL
            OR v_order_phone = ''
            OR e.sender_phone = v_order_phone
          )
      );
    END IF;

    IF NOT v_direct_payment_verified THEN
      RAISE EXCEPTION 'No se puede acreditar la devolución: el pago directo no tiene confirmación administrativa o conciliación automática verificable.';
    END IF;

    v_refund_amount := v_order.wallet_refund_amount;
    IF v_refund_amount IS NULL OR v_refund_amount <= 0 THEN
      UPDATE public.orders
      SET central_one_response = coalesce(central_one_response,'{}'::jsonb) ||
        jsonb_build_object(
          'external_payment_refund_review',
          jsonb_build_object(
            'required',true,
            'provider_refunded',true,
            'recorded_at',now(),
            'message','El proveedor confirmó la devolución. Este pedido no tiene guardado el equivalente USD para acreditar la wallet y requiere revisión manual.'
          )
        )
      WHERE id = p_order_id;

      RETURN jsonb_build_object(
        'ok',true,
        'refunded',false,
        'reason','legacy_order_missing_wallet_refund_amount',
        'message','El proveedor devolvió el dinero, pero el pedido no tiene el equivalente USD guardado. Requiere revisión manual.'
      );
    END IF;

    v_description := 'Devolución a la wallet: Central One confirmó el reembolso del pedido ' || v_order.order_code;
  ELSE
    RAISE EXCEPTION 'El origen o el método de pago no admite una devolución a la wallet.';
  END IF;

  SELECT * INTO v_existing
  FROM public.wallet_transactions
  WHERE order_id = p_order_id
    AND kind = 'refund'
  LIMIT 1;

  IF NOT FOUND THEN
    INSERT INTO public.wallet_transactions(
      user_id,order_id,kind,amount,currency,description
    )
    VALUES (
      v_order.user_id,p_order_id,'refund',v_refund_amount,'USD',v_description
    )
    ON CONFLICT (order_id)
      WHERE kind = 'refund' AND order_id IS NOT NULL
    DO NOTHING;

    SELECT * INTO v_existing
    FROM public.wallet_transactions
    WHERE order_id = p_order_id
      AND kind = 'refund'
    LIMIT 1;
  END IF;

  IF NOT FOUND
     OR v_existing.user_id IS DISTINCT FROM v_order.user_id
     OR v_existing.currency IS DISTINCT FROM 'USD'
     OR v_existing.amount IS DISTINCT FROM v_refund_amount THEN
    RAISE EXCEPTION 'El movimiento de devolución no coincide con el pedido; no se confirmó el abono.';
  END IF;

  UPDATE public.orders
  SET central_one_response =
    (coalesce(central_one_response,'{}'::jsonb) - 'external_payment_refund_review') ||
    jsonb_build_object(
      'wallet_refund',
      jsonb_build_object(
        'refunded',true,
        'credited_amount',v_existing.amount,
        'currency',v_existing.currency,
        'confirmed_by_provider',true,
        'recorded_at',now(),
        'original_payment_method',v_order.payment_method
      )
    )
  WHERE id = p_order_id;

  RETURN jsonb_build_object(
    'ok',true,
    'refunded',true,
    'credited_amount',v_existing.amount,
    'currency',v_existing.currency,
    'reason',case when v_order.payment_source = 'wallet'
      then 'wallet_purchase_provider_refund'
      else 'direct_payment_provider_refund_to_wallet'
    end
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.refund_wallet_order_after_provider_refund(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.refund_wallet_order_after_provider_refund(uuid,uuid) TO service_role;
