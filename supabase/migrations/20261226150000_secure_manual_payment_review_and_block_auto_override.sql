-- The admin panel calls public.admin_update_order_status to review a direct
-- payment. This RPC was missing from the current test database. Create it with
-- strict admin identity checks and keep payment confirmation separate from
-- the later Central One authorization RPC.
--
-- Also harden the orders trigger so direct table updates cannot manually
-- confirm automatic methods. ETECSA and BANDEC reconciliation run with the
-- service role and must attach their own trusted payment event.
DO $migration$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure)
  INTO v_def;

  v_anchor := E'BEGIN\n  IF NEW.status IS DISTINCT FROM OLD.status THEN';
  IF position(v_anchor in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el inicio del guard de estados de pedidos.';
  END IF;

  v_insert :=
    E'BEGIN\n' ||
    E'  IF OLD.payment_source = ''direct'' AND NEW.status = ''completed'' AND OLD.status IS DISTINCT FROM ''processing'' THEN\n' ||
    E'    RAISE EXCEPTION ''Una compra directa solo puede completarse después de su autorización y respuesta de Central One.'';\n' ||
    E'  END IF;\n' ||
    E'  IF OLD.payment_source = ''direct'' AND NEW.status = ''processing'' THEN\n' ||
    E'    IF OLD.status IS DISTINCT FROM ''payment_review'' THEN\n' ||
    E'      RAISE EXCEPTION ''El pago solo puede confirmarse desde la etapa de revisión.'';\n' ||
    E'    END IF;\n' ||
    E'    IF OLD.payment_method = ''Saldo móvil'' THEN\n' ||
    E'      IF auth.uid() IS NOT NULL\n' ||
    E'         OR NEW.payment_confirmation_source IS DISTINCT FROM ''ete_cubacel''\n' ||
    E'         OR NEW.payment_confirmation_event_id IS NULL\n' ||
    E'         OR NEW.payment_confirmed_by IS NOT NULL\n' ||
    E'         OR NOT EXISTS (\n' ||
    E'           SELECT 1 FROM private.ete_cubacel_events e\n' ||
    E'           WHERE e.id = NEW.payment_confirmation_event_id\n' ||
    E'             AND e.status = ''pending''\n' ||
    E'             AND e.matched_order_id IS NULL\n' ||
    E'             AND e.amount = round(coalesce(NEW.price, 0), 2)\n' ||
    E'             AND e.sender_phone = CASE\n' ||
    E'               WHEN length(regexp_replace(coalesce(NEW.payment_sender_phone, ''''), ''[^0-9]'', '''', ''g'')) = 10\n' ||
    E'                 AND left(regexp_replace(coalesce(NEW.payment_sender_phone, ''''), ''[^0-9]'', '''', ''g''), 2) = ''53''\n' ||
    E'               THEN substring(regexp_replace(coalesce(NEW.payment_sender_phone, ''''), ''[^0-9]'', '''', ''g'') FROM 3)\n' ||
    E'               ELSE regexp_replace(coalesce(NEW.payment_sender_phone, ''''), ''[^0-9]'', '''', ''g'')\n' ||
    E'             END\n' ||
    E'         ) THEN\n' ||
    E'        RAISE EXCEPTION ''Saldo móvil solo se confirma con un evento ETECSA válido y único.'';\n' ||
    E'      END IF;\n' ||
    E'    ELSIF OLD.payment_method = ''Transferencia CUP'' AND OLD.payment_submethod = ''transfermovil'' THEN\n' ||
    E'      IF auth.uid() IS NOT NULL\n' ||
    E'         OR NEW.payment_confirmation_source IS DISTINCT FROM ''transfermovil''\n' ||
    E'         OR NEW.payment_confirmation_transfer_event_id IS NULL\n' ||
    E'         OR NEW.payment_confirmed_by IS NOT NULL\n' ||
    E'         OR NOT EXISTS (\n' ||
    E'           SELECT 1 FROM private.transfer_cup_events e\n' ||
    E'           WHERE e.id = NEW.payment_confirmation_transfer_event_id\n' ||
    E'             AND e.status = ''matched''\n' ||
    E'             AND e.candidate_order_id = NEW.id\n' ||
    E'             AND e.credit_verified_at IS NOT NULL\n' ||
    E'             AND e.amount = round(coalesce(NEW.price, 0), 2)\n' ||
    E'             AND e.transaction_reference = upper(regexp_replace(btrim(coalesce(NEW.payment_reference, '''')), ''[[:space:]]+'', '''', ''g''))\n' ||
    E'         ) THEN\n' ||
    E'        RAISE EXCEPTION ''Transfermóvil solo se confirma con un evento PAGOxMOVIL validado para este pedido.'';\n' ||
    E'      END IF;\n' ||
    E'    ELSE\n' ||
    E'      IF auth.uid() IS NULL\n' ||
    E'         OR NEW.payment_confirmation_source IS DISTINCT FROM ''admin_manual''\n' ||
    E'         OR NEW.payment_confirmed_by IS DISTINCT FROM auth.uid()\n' ||
    E'         OR NEW.payment_confirmed_at IS NULL\n' ||
    E'         OR NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = auth.uid() AND p.role = ''admin'') THEN\n' ||
    E'        RAISE EXCEPTION ''Este método requiere confirmación manual de un administrador autenticado.'';\n' ||
    E'      END IF;\n' ||
    E'    END IF;\n' ||
    E'  END IF;\n' ||
    v_anchor;

  v_def := replace(v_def, v_anchor, v_insert);
  IF position('Saldo móvil solo se confirma con un evento ETECSA válido y único.' in v_def) = 0
     OR position('Transfermóvil solo se confirma con un evento PAGOxMOVIL validado para este pedido.' in v_def) = 0
     OR position('Este método requiere confirmación manual de un administrador autenticado.' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudieron instalar las barreras de confirmación automática/manual.';
  END IF;
  EXECUTE v_def;
END
$migration$;

CREATE OR REPLACE FUNCTION public.admin_update_order_status(
  p_order_id uuid,
  p_status text,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_admin_id uuid := auth.uid();
  v_order public.orders%rowtype;
  v_reason text := btrim(coalesce(p_reason, ''));
BEGIN
  IF v_admin_id IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.id = v_admin_id AND p.role = 'admin'
     ) THEN
    RAISE EXCEPTION 'No tienes permiso para revisar pagos.';
  END IF;

  IF p_order_id IS NULL OR p_status IS NULL OR p_status NOT IN ('processing', 'rejected') THEN
    RAISE EXCEPTION 'La acción solicitada para el pedido no es válida.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders o
  WHERE o.id = p_order_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos ese pedido.';
  END IF;

  IF p_status = 'rejected' THEN
    IF v_order.status = 'rejected' THEN
      RETURN jsonb_build_object('success', true, 'status', 'rejected', 'already_rejected', true);
    END IF;
    IF v_order.status NOT IN ('pending', 'payment_review') THEN
      RAISE EXCEPTION 'Solo puedes rechazar un pedido que aún no haya sido confirmado.';
    END IF;
    IF length(v_reason) < 5 OR length(v_reason) > 500 THEN
      RAISE EXCEPTION 'Escribe un motivo de rechazo entre 5 y 500 caracteres.';
    END IF;

    UPDATE public.orders
    SET status = 'rejected',
        customer_rejection_reason = v_reason
    WHERE id = p_order_id
      AND status IN ('pending', 'payment_review');

    IF NOT FOUND THEN
      RAISE EXCEPTION 'El pedido cambió mientras se procesaba el rechazo. Actualiza la lista.';
    END IF;

    RETURN jsonb_build_object('success', true, 'status', 'rejected', 'order_id', p_order_id);
  END IF;

  IF v_order.status = 'processing'
     AND v_order.payment_source = 'direct'
     AND v_order.payment_confirmation_source = 'admin_manual'
     AND v_order.payment_confirmed_by = v_admin_id
     AND v_order.payment_confirmed_at IS NOT NULL
     AND v_order.central_one_order_id IS NULL THEN
    RETURN jsonb_build_object('success', true, 'status', 'processing', 'already_confirmed', true);
  END IF;

  IF v_order.status IS DISTINCT FROM 'payment_review' THEN
    RAISE EXCEPTION 'El pedido debe tener un comprobante recibido y estar en revisión.';
  END IF;

  IF v_order.payment_source IS DISTINCT FROM 'direct' THEN
    RAISE EXCEPTION 'Este pedido no corresponde a una revisión manual de pago externo.';
  END IF;

  IF v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects so
       WHERE so.bucket_id = 'payment-proofs'
         AND so.name = v_order.proof_path
     ) THEN
    RAISE EXCEPTION 'No se puede confirmar el pago: falta la captura recibida por el servidor.';
  END IF;

  IF v_order.payment_method = 'Saldo móvil' THEN
    RAISE EXCEPTION 'Saldo móvil se confirma automáticamente con el SMS de ETECSA; no se puede acreditar manualmente desde esta bandeja.';
  END IF;

  IF v_order.payment_method = 'Transferencia CUP'
     AND v_order.payment_submethod = 'transfermovil' THEN
    RAISE EXCEPTION 'Transfermóvil se confirma automáticamente con PAGOxMOVIL; las excepciones deben resolverse desde la conciliación, no con confirmación manual.';
  END IF;

  IF v_order.payment_method NOT IN ('Transferencia CUP', 'USDT') THEN
    RAISE EXCEPTION 'Este método no está habilitado para revisión manual.';
  END IF;

  IF v_order.payment_method = 'Transferencia CUP'
     AND v_order.payment_submethod IS NOT NULL
     AND v_order.payment_submethod NOT IN ('enzona', 'mitransfer', 'hipone') THEN
    RAISE EXCEPTION 'El submétodo CUP no admite revisión manual.';
  END IF;

  IF v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.payment_confirmation_source IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_confirmation_transfer_event_id IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL THEN
    RAISE EXCEPTION 'El pedido ya tiene datos de confirmación o envío. Actualiza la lista y revisa su estado.';
  END IF;

  UPDATE public.orders
  SET status = 'processing',
      payment_confirmed_at = now(),
      payment_confirmed_by = v_admin_id,
      payment_confirmation_source = 'admin_manual'
  WHERE id = p_order_id
    AND status = 'payment_review'
    AND payment_confirmed_at IS NULL
    AND payment_confirmed_by IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió mientras se confirmaba el pago. Actualiza la lista.';
  END IF;

  RETURN jsonb_build_object(
    'success', true,
    'status', 'processing',
    'order_id', p_order_id,
    'payment_confirmation_source', 'admin_manual'
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.admin_update_order_status(uuid, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.admin_update_order_status(uuid, text, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.admin_update_order_status(uuid, text, text) TO authenticated;
