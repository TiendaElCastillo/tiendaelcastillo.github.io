-- Correct production checkout RPC and status guard for optional Transferencia CUP sender phone.

-- Saldo móvil continues to require a valid sender phone. CUP allows it to be omitted;

-- if supplied, the phone must still be a valid Cuban mobile number.

DO $migration$

BEGIN

  IF to_regprocedure('private.submit_payment_proof(uuid,text,text,text,numeric)') IS NOT NULL THEN

    EXECUTE $sql$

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
     AND nullif(btrim(coalesce(p_sender_phone, '')), '') IS NOT NULL THEN
    IF v_phone_digits !~ '^[0-9]{8,15}$' OR v_phone !~ '^[+]?[0-9]{8,15}$' THEN
      RAISE EXCEPTION 'Si indicas un móvil de contacto para Transferencia CUP, debe ser un número válido.';
    END IF;
  END IF;

  IF v_order.payment_method = 'Transferencia CUP' THEN
    IF v_reference IS NULL OR length(v_reference) < 3 OR length(v_reference) > 100 THEN
      RAISE EXCEPTION 'Escribe el número de transacción bancaria.';
    END IF;
    IF p_reported_amount IS NOT NULL THEN
      RAISE EXCEPTION 'No envíes un importe manual para la transferencia bancaria.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('castle-payment-reference:CUP:' || v_reference, 0));
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id <> p_order_id
        AND o.payment_method = 'Transferencia CUP'
        AND upper(regexp_replace(coalesce(o.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese número de transferencia ya fue utilizado en otro pedido.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'Transferencia CUP'
        AND upper(regexp_replace(coalesce(d.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
    ) THEN
      RAISE EXCEPTION 'Ese número de transferencia ya fue utilizado en un depósito de wallet.';
    END IF;

  ELSIF v_order.payment_method = 'Saldo móvil' THEN
    -- ETECSA reception is checked against the expected package price and sender SMS.
    -- The customer's duplicate amount field is no longer required.
    IF v_reference IS NOT NULL THEN
      RAISE EXCEPTION 'El saldo móvil no utiliza número de transferencia. Envía el teléfono remitente y la captura de confirmación.';
    END IF;

  ELSIF v_order.payment_method = 'USDT' THEN
    IF v_reference IS NULL OR v_reference !~ '^[A-Fa-f0-9]{64}$' THEN
      RAISE EXCEPTION 'Escribe el hash/TxID válido de 64 caracteres hexadecimales.';
    END IF;

    PERFORM pg_advisory_xact_lock(hashtextextended('castle-payment-reference:USDT:' || lower(v_reference), 0));
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id <> p_order_id
        AND o.payment_method = 'USDT'
        AND lower(coalesce(o.payment_reference,'')) = lower(v_reference)
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID USDT ya fue utilizado en otro pedido.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'USDT'
        AND lower(coalesce(d.txid,'')) = lower(v_reference)
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID ya fue utilizado en un depósito de wallet.';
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
      status = 'payment_review'
  WHERE id = p_order_id
    AND user_id = v_uid
    AND status = 'pending'
    AND proof_path IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió de estado y ya no admite cambios.';
  END IF;

  RETURN jsonb_build_object(
    'order_id', v_order.id,
    'order_code', v_order.order_code,
    'status', 'payment_review'
  );
END;
$function$;

    $sql$;

  END IF;

  IF to_regprocedure('public.guard_order_status_update()') IS NOT NULL THEN

    EXECUTE $sql$

CREATE OR REPLACE FUNCTION public.guard_order_status_update()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_sender_digits text;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.payment_source = 'direct'
       AND NEW.status IN ('payment_review','processing','completed') THEN
      IF NEW.proof_path IS NULL
         OR NOT EXISTS (
           SELECT 1
           FROM storage.objects so
           WHERE so.bucket_id = 'payment-proofs'
             AND so.name = NEW.proof_path
         ) THEN
        RAISE EXCEPTION 'Este pedido no puede avanzar: falta la captura recibida por el servidor.';
      END IF;
    END IF;

    IF OLD.payment_source = 'direct'
       AND NEW.status IN ('payment_review','processing','completed') THEN
      v_sender_digits := regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g');

      IF NEW.payment_method = 'Transferencia CUP' THEN
        IF NEW.payment_reference IS NULL
           OR length(btrim(NEW.payment_reference)) < 3
           OR length(btrim(NEW.payment_reference)) > 100
           OR (
             nullif(btrim(coalesce(NEW.payment_sender_phone, '')), '') IS NOT NULL
             AND v_sender_digits !~ '^53[56][0-9]{7}$'
           )
           OR NEW.payment_reported_amount IS NOT NULL THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el número de transacción y el importe correcto.';
        END IF;

      ELSIF NEW.payment_method = 'Saldo móvil' THEN
        IF NEW.payment_reference IS NOT NULL
           OR v_sender_digits !~ '^53[56][0-9]{7}$'
           OR (
             NEW.payment_reported_amount IS NOT NULL
             AND NEW.payment_reported_amount IS DISTINCT FROM OLD.payment_reported_amount
           ) THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el móvil remitente y adjunta la captura del pago.';
        END IF;

      ELSIF NEW.payment_method = 'USDT' THEN
        IF NEW.payment_reference IS NULL
           OR NEW.payment_reference !~ '^[A-Fa-f0-9]{64}$'
           OR (
             NEW.payment_reported_amount IS NOT NULL
             AND NEW.payment_reported_amount IS DISTINCT FROM OLD.payment_reported_amount
           )
           OR nullif(btrim(coalesce(NEW.payment_sender_phone,'')), '') IS NOT NULL THEN
          RAISE EXCEPTION 'No se puede enviar a revisión: completa el TxID y adjunta la captura del envío USDT.';
        END IF;

      ELSE
        RAISE EXCEPTION 'Este método de pago no admite revisión de comprobantes.';
      END IF;
    END IF;

    IF OLD.payment_source = 'direct'
       AND OLD.status = 'payment_review'
       AND NEW.status = 'processing'
       AND NEW.paid_at IS NULL THEN
      NEW.paid_at := now();
    END IF;

    IF OLD.payment_source = 'wallet'
       AND NEW.status = 'processing'
       AND NEW.paid_at IS NULL THEN
      NEW.paid_at := now();
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

    $sql$;

  END IF;

END;

$migration$;