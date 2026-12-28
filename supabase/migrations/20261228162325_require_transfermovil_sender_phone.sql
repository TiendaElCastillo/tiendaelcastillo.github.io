BEGIN;

-- Transfermóvil requires the customer's own sending mobile. EnZona, iPhone
-- and MiTransfer continue to reject a sender-mobile field entirely.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.submit_payment_proof(uuid,text,text,text,numeric)'::regprocedure
  ) INTO v_def;

  v_old := $old$
  ELSIF v_order.payment_method = 'Transferencia CUP'
     AND coalesce(v_order.payment_submethod,'transfermovil') = 'transfermovil'
     AND nullif(btrim(coalesce(p_sender_phone,'')),'') IS NOT NULL THEN
    IF v_phone_digits !~ '^[0-9]{8,15}$' OR v_phone !~ '^[+]?[0-9]{8,15}$' THEN
      RAISE EXCEPTION 'Si indicas el móvil de origen para Transfermóvil, debe ser un número válido.';
    END IF;
$old$;

  v_new := $new$
  ELSIF v_order.payment_method = 'Transferencia CUP'
     AND coalesce(v_order.payment_submethod,'transfermovil') = 'transfermovil' THEN
    IF v_phone_digits !~ '^53[56][0-9]{7}$' OR v_phone !~ '^\+?53[56][0-9]{7}$' THEN
      RAISE EXCEPTION 'Escribe el móvil cubano desde el que realizaste la transferencia por Transfermóvil.';
    END IF;
$new$;

  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('Escribe el móvil cubano desde el que realizaste la transferencia por Transfermóvil.' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación actual de móvil remitente en submit_payment_proof.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- The order-status trigger is the last database guard. Transfermóvil must
-- store a valid Cuban sender mobile; the other CUP submethods must store none.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure)
  INTO v_def;

  v_old := $old$
           OR (coalesce(NEW.payment_submethod,'transfermovil') = 'transfermovil' AND nullif(btrim(coalesce(NEW.payment_sender_phone,'')),'') IS NOT NULL AND v_sender_digits !~ '^53[56][0-9]{7}$')
$old$;

  v_new := $new$
           OR (coalesce(NEW.payment_submethod,'transfermovil') = 'transfermovil' AND v_sender_digits !~ '^53[56][0-9]{7}$')
$new$;

  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('coalesce(NEW.payment_submethod,''transfermovil'') = ''transfermovil'' AND v_sender_digits !~ ''^53[56][0-9]{7}$''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación final del móvil remitente en guard_order_status_update.';
  END IF;

  EXECUTE v_def;
END
$migration$;

COMMIT;
