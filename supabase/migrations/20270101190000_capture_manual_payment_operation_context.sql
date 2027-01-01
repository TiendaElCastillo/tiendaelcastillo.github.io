ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_operation_details jsonb NOT NULL DEFAULT '{}'::jsonb;

ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_payment_operation_details_shape;

ALTER TABLE public.orders
  ADD CONSTRAINT orders_payment_operation_details_shape
  CHECK (
    jsonb_typeof(payment_operation_details) = 'object'
    AND payment_operation_details - ARRAY['operation_at','source_hint','operation_reference'] = '{}'::jsonb
    AND (
      NOT (payment_operation_details ? 'operation_at')
      OR (
        jsonb_typeof(payment_operation_details->'operation_at') = 'string'
        AND length(payment_operation_details->>'operation_at') BETWEEN 20 AND 40
      )
    )
    AND (
      NOT (payment_operation_details ? 'source_hint')
      OR (
        jsonb_typeof(payment_operation_details->'source_hint') = 'string'
        AND length(btrim(payment_operation_details->>'source_hint')) BETWEEN 1 AND 80
        AND (payment_operation_details->>'source_hint') !~ '[0-9]{5,}'
      )
    )
    AND (
      NOT (payment_operation_details ? 'operation_reference')
      OR (
        jsonb_typeof(payment_operation_details->'operation_reference') = 'string'
        AND length(btrim(payment_operation_details->>'operation_reference')) BETWEEN 3 AND 100
        AND (payment_operation_details->>'operation_reference') !~* '(otp|pin|password|contraseña|clave|token)'
      )
    )
  );

CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_context(
  p_order_id uuid,
  p_product_id uuid,
  p_player_id text,
  p_player_name text,
  p_payment_method text,
  p_player_id_validation_token uuid,
  p_privacy_policy_version text,
  p_reference text,
  p_sender_phone text,
  p_payment_submethod text,
  p_operation_at timestamptz,
  p_source_hint text,
  p_operation_reference text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_is_manual_cup boolean := p_payment_method = 'Transferencia CUP'
    AND p_payment_submethod IN ('enzona','mitransfer','banca_remota');
  v_source_hint text := nullif(btrim(coalesce(p_source_hint, '')), '');
  v_operation_reference text := nullif(btrim(coalesce(p_operation_reference, '')), '');
  v_context jsonb := '{}'::jsonb;
  v_existing_context jsonb;
  v_order public.orders%rowtype;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión para enviar el comprobante.';
  END IF;

  IF v_is_manual_cup THEN
    IF p_operation_at IS NULL THEN
      RAISE EXCEPTION 'Indica la fecha y hora aproximada de la operación.';
    END IF;
    IF p_operation_at > now() + interval '5 minutes' THEN
      RAISE EXCEPTION 'La fecha y hora de la operación no puede estar en el futuro.';
    END IF;

    IF v_source_hint IS NOT NULL THEN
      IF p_payment_submethod NOT IN ('mitransfer','banca_remota')
         OR length(v_source_hint) > 80
         OR v_source_hint ~ '[0-9]{5,}'
         OR v_source_hint ~* '(otp|pin|password|contraseña|clave|token)' THEN
        RAISE EXCEPTION 'Escribe solo el nombre o los últimos cuatro dígitos visibles del origen. No incluyas claves ni datos completos.';
      END IF;
    END IF;

    IF v_operation_reference IS NOT NULL THEN
      IF p_payment_submethod <> 'banca_remota'
         OR length(v_operation_reference) < 3
         OR length(v_operation_reference) > 100
         OR v_operation_reference ~* '(otp|pin|password|contraseña|clave|token)' THEN
        RAISE EXCEPTION 'En iPhone solo puedes indicar la referencia visible de la operación. Nunca escribas un PIN, OTP o contraseña.';
      END IF;
    END IF;

    v_context := jsonb_strip_nulls(jsonb_build_object(
      'operation_at', p_operation_at,
      'source_hint', v_source_hint,
      'operation_reference', v_operation_reference
    ));
  ELSE
    IF p_operation_at IS NOT NULL
       OR v_source_hint IS NOT NULL
       OR v_operation_reference IS NOT NULL THEN
      RAISE EXCEPTION 'Este método de pago no utiliza datos adicionales de operación.';
    END IF;
  END IF;

  -- Delegate all existing product, player, payment reference, sender phone,
  -- proof storage, duplicate-attempt and payment-state checks without changing them.
  v_result := private.create_direct_order_with_payment_proof(
    p_order_id,
    p_product_id,
    p_player_id,
    p_player_name,
    p_payment_method,
    p_player_id_validation_token,
    p_privacy_policy_version,
    p_reference,
    p_sender_phone,
    p_payment_submethod
  );

  IF v_is_manual_cup THEN
    SELECT *
      INTO v_order
    FROM public.orders o
    WHERE o.id = p_order_id
      AND o.user_id = v_uid
    FOR UPDATE;

    IF NOT FOUND
       OR v_order.payment_source IS DISTINCT FROM 'direct'
       OR v_order.status IS DISTINCT FROM 'payment_review'
       OR v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
       OR v_order.payment_submethod IS DISTINCT FROM p_payment_submethod
       OR v_order.proof_path IS NULL THEN
      RAISE EXCEPTION 'No se pudo vincular la información de la operación al pedido y su comprobante.';
    END IF;

    v_existing_context := coalesce(v_order.payment_operation_details, '{}'::jsonb);
    IF v_existing_context = '{}'::jsonb THEN
      UPDATE public.orders
      SET payment_operation_details = v_context
      WHERE id = p_order_id
        AND user_id = v_uid
        AND payment_operation_details = '{}'::jsonb;
    ELSIF v_existing_context IS DISTINCT FROM v_context THEN
      RAISE EXCEPTION 'Este intento ya fue recibido con otros datos de operación. No se modificó el pedido.';
    END IF;
  END IF;

  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION private.create_direct_order_with_payment_context(
  uuid,uuid,text,text,text,uuid,text,text,text,text,timestamptz,text,text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.create_direct_order_with_payment_context(
  uuid,uuid,text,text,text,uuid,text,text,text,text,timestamptz,text,text
) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_direct_order_with_payment_context(
  p_order_id uuid,
  p_product_id uuid,
  p_player_id text,
  p_player_name text,
  p_payment_method text,
  p_player_id_validation_token uuid,
  p_privacy_policy_version text,
  p_reference text,
  p_sender_phone text,
  p_payment_submethod text,
  p_operation_at timestamptz,
  p_source_hint text,
  p_operation_reference text
)
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT private.create_direct_order_with_payment_context(
    $1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13
  );
$function$;

REVOKE ALL ON FUNCTION public.create_direct_order_with_payment_context(
  uuid,uuid,text,text,text,uuid,text,text,text,text,timestamptz,text,text
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_direct_order_with_payment_context(
  uuid,uuid,text,text,text,uuid,text,text,text,text,timestamptz,text,text
) TO authenticated;
