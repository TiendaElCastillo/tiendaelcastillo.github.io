BEGIN;

-- 1) MiTransfer is now ready for controlled manual review. Allow the submethod
-- through the proof reservation RPC; creation still waits until Storage proves
-- the uploaded object exists and matches the reserved file metadata.
DO $migration$
DECLARE
  v_def text;
  v_old text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_new text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';
BEGIN
  SELECT pg_get_functiondef(
    'private.prepare_direct_order_proof(uuid,text,bigint,text)'::regprocedure
  ) INTO v_def;

  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la lista de submétodos en prepare_direct_order_proof.';
  END IF;

  v_def := replace(v_def, v_old, v_new);

  IF position(v_old IN v_def) > 0 OR position(v_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo habilitar la preparación segura de comprobantes MiTransfer.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- 2) Align the atomic order-creation RPC with the owner's exact instructions:
-- EnZona: card + receiver-confirmation mobile + transfer number + uncropped proof.
-- iPhone: our card + screenshot upload; no app name, transaction reference, or sender phone.
-- MiTransfer: destination mobile + transaction number + screenshot.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_old := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_new := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';

  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la lista de submétodos en create_direct_order_with_payment_proof.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
WHEN 'enzona' THEN
          pm.instructions ~* 'enzona'
          AND pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
          AND regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})'))[1], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
        $old$;
  v_new := $new$
WHEN 'enzona' THEN
          pm.instructions ~* 'enzona'
          AND pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
          AND regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})'))[1], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          AND pm.instructions ~* 'n[uú]mero de transferencia'
          AND pm.instructions ~* 'captura'
          AND pm.instructions ~* 'sin recortar'
        $new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el bloque de configuración EnZona.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
WHEN 'banca_remota' THEN
          pm.instructions ~* '(aplicación|app)([[:space:]]+de pago)?[[:space:]]*:?[[:space:]]*[^.;]+'
          AND (
            pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
            OR regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          )
          AND pm.instructions ~* 'pantalla de confirmación'
          AND pm.instructions ~* 'captura'
        $old$;
  v_new := $new$
WHEN 'banca_remota' THEN
          pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
          AND pm.instructions ~* 'captura'
        $new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el bloque de configuración iPhone.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
        $old$;
  v_new := $new$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          AND pm.instructions ~* 'n[uú]mero de transferencia'
          AND pm.instructions ~* 'captura'
        $new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el bloque de configuración MiTransfer.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  IF position('p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')' IN v_def) = 0
     OR position('pm.instructions ~* ''pantalla de confirmación''' IN v_def) > 0 THEN
    RAISE EXCEPTION 'La validación de métodos CUP quedó en un estado inesperado.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- 3) EnZona needs a reference; MiTransfer also needs one; iPhone has no
-- reference field at all. Sender phone remains exclusive to Transfermóvil
-- among CUP transfer submethods.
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
    IF coalesce(v_order.payment_submethod,'transfermovil') IN ('mitransfer','banca_remota')
       AND v_reference IS NOT NULL AND (length(v_reference)<3 OR length(v_reference)>100) THEN
      RAISE EXCEPTION 'La referencia opcional debe tener entre 3 y 100 caracteres.';
    END IF;
$old$;
  v_new := $new$
    IF coalesce(v_order.payment_submethod,'transfermovil') = 'mitransfer'
       AND (v_reference IS NULL OR length(v_reference)<3 OR length(v_reference)>100) THEN
      RAISE EXCEPTION 'El número de transferencia MiTransfer es obligatorio.';
    END IF;
    IF coalesce(v_order.payment_submethod,'transfermovil') = 'banca_remota'
       AND v_reference IS NOT NULL THEN
      RAISE EXCEPTION 'iPhone no solicita número de transferencia.';
    END IF;
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación de referencia CUP en submit_payment_proof.';
  END IF;

  v_def := replace(v_def, v_old, v_new);
  EXECUTE v_def;
END
$migration$;

-- 4) The status trigger is the final database guard even if a client skips
-- browser validation. It also rejects a reference on iPhone and requires one
-- for MiTransfer before a direct order can reach payment_review.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure)
  INTO v_def;

  v_old := $old$
           OR (coalesce(NEW.payment_submethod,'transfermovil') IN ('mitransfer','banca_remota') AND NEW.payment_reference IS NOT NULL AND (length(btrim(NEW.payment_reference))<3 OR length(btrim(NEW.payment_reference))>100))
$old$;
  v_new := $new$
           OR (coalesce(NEW.payment_submethod,'transfermovil') = 'mitransfer' AND (NEW.payment_reference IS NULL OR length(btrim(NEW.payment_reference))<3 OR length(btrim(NEW.payment_reference))>100))
           OR (coalesce(NEW.payment_submethod,'transfermovil') = 'banca_remota' AND NEW.payment_reference IS NOT NULL)
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el guard de referencias CUP.';
  END IF;

  v_def := replace(v_def, v_old, v_new);
  EXECUTE v_def;
END
$migration$;

-- 5) Seed the owner's confirmed payment destinations and customer instructions.
-- No sender phone or transaction reference is requested for iPhone.
UPDATE public.payment_methods
SET instructions = 'EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Después de realizar el pago, copia el número de transferencia y pégalo en el formulario. Adjunta una captura completa y sin recortar del mensaje de confirmación, donde se vean la tarjeta a la que transferiste, el importe y el número de transferencia. Revisión manual en menos de 10 minutos.',
    active = true
WHERE name = 'EnZona';

INSERT INTO public.payment_methods(name,instructions,active)
SELECT 'EnZona',
       'EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Después de realizar el pago, copia el número de transferencia y pégalo en el formulario. Adjunta una captura completa y sin recortar del mensaje de confirmación, donde se vean la tarjeta a la que transferiste, el importe y el número de transferencia. Revisión manual en menos de 10 minutos.',
       true
WHERE NOT EXISTS (SELECT 1 FROM public.payment_methods WHERE name='EnZona');

UPDATE public.payment_methods
SET instructions = 'iPhone. Tarjeta receptora: 9234-0699-9730-2710. Transfiere exactamente el importe que aparece en el checkout. Para verificar el pago solo debes adjuntar una captura que demuestre que realizaste la transferencia. No se solicita número de operación ni móvil remitente. Revisión manual en menos de 10 minutos.',
    active = true
WHERE name IN ('iPhone','Hipone');

INSERT INTO public.payment_methods(name,instructions,active)
SELECT 'iPhone',
       'iPhone. Tarjeta receptora: 9234-0699-9730-2710. Transfiere exactamente el importe que aparece en el checkout. Para verificar el pago solo debes adjuntar una captura que demuestre que realizaste la transferencia. No se solicita número de operación ni móvil remitente. Revisión manual en menos de 10 minutos.',
       true
WHERE NOT EXISTS (SELECT 1 FROM public.payment_methods WHERE name IN ('iPhone','Hipone'));

UPDATE public.payment_methods
SET instructions = 'Bolsa MiTransfer. Número de teléfono de destino: 56923122. Transfiere exactamente el importe que aparece en el checkout. Después de pagar, copia el número de transferencia y pégalo en el formulario. Adjunta una captura completa y sin recortar donde se vea la confirmación y los datos necesarios para comprobar la operación. Revisión manual en menos de 10 minutos.',
    active = true
WHERE name = 'Bolsa MiTransfer';

INSERT INTO public.payment_methods(name,instructions,active)
SELECT 'Bolsa MiTransfer',
       'Bolsa MiTransfer. Número de teléfono de destino: 56923122. Transfiere exactamente el importe que aparece en el checkout. Después de pagar, copia el número de transferencia y pégalo en el formulario. Adjunta una captura completa y sin recortar donde se vea la confirmación y los datos necesarios para comprobar la operación. Revisión manual en menos de 10 minutos.',
       true
WHERE NOT EXISTS (SELECT 1 FROM public.payment_methods WHERE name='Bolsa MiTransfer');

COMMIT;
