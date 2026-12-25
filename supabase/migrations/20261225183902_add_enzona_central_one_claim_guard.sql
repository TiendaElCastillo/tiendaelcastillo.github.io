-- Allow only the protected server-side Central One dispatcher to claim EnZona-confirmed orders.
CREATE OR REPLACE FUNCTION public.claim_central_one_enzona_order(p_order_id uuid, p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_product public.products%rowtype;
  v_event private.enzona_cup_events%rowtype;
  v_key text;
  v_target_schema_supported boolean := false;
  v_order_reference text;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id=p_order_id FOR UPDATE;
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
  FROM private.enzona_cup_events
  WHERE id=p_event_id
    AND status='matched'
    AND candidate_order_id=p_order_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'El aviso EnZona todavía no tiene un pago único y conciliado para este pedido.';
  END IF;

  v_order_reference:=upper(regexp_replace(btrim(coalesce(v_order.payment_reference,'')),'[[:space:]]+','','g'));

  IF v_order.payment_confirmation_source IS DISTINCT FROM 'enzona'
     OR v_order.payment_confirmation_enzona_event_id IS DISTINCT FROM p_event_id
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_confirmation_transfer_event_id IS NOT NULL
     OR v_order.payment_source IS DISTINCT FROM 'direct'
     OR v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR v_order.payment_submethod IS DISTINCT FROM 'enzona'
     OR v_order.status <> 'processing'
     OR v_order.payment_confirmed_at IS NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NULL
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id='payment-proofs' AND name=v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.provider_product_id IS NULL
     OR v_order.provider_region IS NULL THEN
    RAISE EXCEPTION 'El pago EnZona no conserva una confirmación válida. No se enviará la recarga.';
  END IF;

  IF round(coalesce(v_order.price,0),2) IS DISTINCT FROM v_event.amount
     OR v_order.payment_reported_amount IS NOT NULL
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR abs(extract(epoch FROM (v_order.created_at-v_event.posted_at)))>3600
     OR v_event.status IS DISTINCT FROM 'matched'
     OR v_event.candidate_order_id IS DISTINCT FROM v_order.id
     OR NOT (v_order.central_one_status = ANY(ARRAY['not_submitted','submitting','retryable','unknown'])) THEN
    RAISE EXCEPTION 'Los datos del pago EnZona o del pedido cambiaron. Se bloqueó el envío.';
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.enzona_cup_events other_event
    WHERE other_event.candidate_order_id=v_order.id
      AND other_event.id<>p_event_id
  ) THEN
    RAISE EXCEPTION 'Este pedido ya está vinculado a otro aviso EnZona.';
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id=v_order.product_id;
  IF NOT FOUND OR v_product.active IS DISTINCT FROM true
     OR v_product.provider_product_id IS DISTINCT FROM v_order.provider_product_id
     OR upper(coalesce(v_product.provider_region,'')) <> upper(coalesce(v_order.provider_region,''))
     OR coalesce(v_product.provider_validation_supported,false) IS DISTINCT FROM true
     OR lower(coalesce(v_product.provider_status,'')) <> 'active'
     OR v_product.provider_in_stock IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'El paquete ya no está habilitado o disponible en Central One.';
  END IF;

  IF lower(coalesce(v_product.game,''))='mobile legends: bang bang'
     AND upper(coalesce(v_product.provider_region,''))<>'GLOBAL' THEN
    RAISE EXCEPTION 'Mobile Legends solo se vende en la región GLOBAL. Este pedido no se enviará.';
  END IF;

  IF lower(coalesce(v_product.game,''))='mobile legends: bang bang' THEN
    v_target_schema_supported:=private.mobile_legends_target_schema_supported(
      v_product.provider_target_fields,v_product.provider_target_schema
    );
  ELSE
    v_target_schema_supported:=coalesce(
      private.additional_game_target_schema_supported(
        v_product.provider_target_fields,v_product.provider_target_schema
      ),false
    );
  END IF;

  IF coalesce(v_product.provider_requires_target,false) IS DISTINCT FROM true
     OR NOT v_target_schema_supported THEN
    RAISE EXCEPTION 'El formato de datos del jugador cambió. La recarga quedó bloqueada.';
  END IF;

  IF v_order.central_one_status='submitting'
     AND v_order.central_one_submitted_at>now()-interval '90 seconds' THEN
    RETURN jsonb_build_object('claim_status','in_progress');
  END IF;

  v_key:=coalesce(v_order.central_one_idempotency_key,
    'TC_ORDER_'||replace(v_order.id::text,'-',''));

  UPDATE public.orders
  SET central_one_idempotency_key=v_key,
      central_one_status='submitting',
      central_one_submitted_at=now(),
      central_one_checked_at=now(),
      central_one_error_code=NULL,
      central_one_error_message=NULL
  WHERE id=p_order_id;

  INSERT INTO private.enzona_cup_audit(event_id,order_id,device_id,action,reason,details)
  VALUES (
    p_event_id,p_order_id,v_event.device_id,'central_one_claimed','scheduled_server_dispatch',
    jsonb_build_object('idempotency_key',v_key,'amount_cup',v_event.amount,'transaction_reference',v_event.transaction_reference)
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

REVOKE ALL ON FUNCTION public.claim_central_one_enzona_order(uuid,uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_central_one_enzona_order(uuid,uuid) TO service_role;
