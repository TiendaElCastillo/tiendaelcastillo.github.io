BEGIN;

-- Apply the allowlist patch only where production still has the older version.
-- Staging may already contain the expanded allowlist from a newer diagnostic branch.
DO $migration$
DECLARE
  v_def text;
  v_old text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_new text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';
BEGIN
  SELECT pg_get_functiondef('private.prepare_direct_order_proof(uuid,text,bigint,text)'::regprocedure)
  INTO v_def;

  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position(v_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'La lista de submétodos de prepare_direct_order_proof no coincide con una versión conocida.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- Patch the atomic RPC that creates a direct order only after the object has
-- been uploaded to Storage and its metadata has been verified.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
  v_mitransfer_old text;
  v_mitransfer_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_old := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_new := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position(v_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'La lista de submétodos de create_direct_order_with_payment_proof no coincide con una versión conocida.';
  END IF;

  -- Exact old/new EnZona validator. On staging, where the EnZona branch may
  -- not exist yet, insert the same validator immediately before MiTransfer.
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
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('pm.instructions ~* ''sin recortar''' IN v_def) = 0 THEN
    -- Insert after the Transfermóvil branch and before the MiTransfer branch.
    v_mitransfer_old := $old$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
        $old$;
    IF position(v_mitransfer_old IN v_def) = 0 THEN
      RAISE EXCEPTION 'No se encontró el ancla MiTransfer para insertar la validación EnZona.';
    END IF;
    v_def := replace(v_def,v_mitransfer_old,v_new || v_mitransfer_old);
  END IF;

  -- iPhone only needs the destination card in the instructions. No exact app,
  -- bank screen name, transaction reference, or sender phone is required.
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
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('WHEN ''banca_remota'' THEN' || chr(10) || '          pm.instructions ~* ''(cuenta|tarjeta)''' IN v_def) = 0 THEN
    v_mitransfer_old := $old$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
        $old$;
    IF position(v_mitransfer_old IN v_def) = 0 THEN
      RAISE EXCEPTION 'No se encontró el ancla MiTransfer para insertar la validación iPhone.';
    END IF;
    v_def := replace(v_def,v_mitransfer_old,v_new || v_mitransfer_old);
  END IF;

  -- MiTransfer: destination phone, a required transfer number in the
  -- instructions, and proof-upload guidance are all required to expose it.
  v_mitransfer_old := $old$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
        $old$;
  v_mitransfer_new := $new$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          AND pm.instructions ~* 'n[uú]mero de transferencia'
          AND pm.instructions ~* 'captura'
        $new$;
  IF position(v_mitransfer_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_mitransfer_old,v_mitransfer_new);
  ELSIF position(v_mitransfer_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró una validación de destino conocida para MiTransfer.';
  END IF;

  IF position('p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')' IN v_def) = 0
     OR position('pm.instructions ~* ''n[uú]mero de transferencia''' IN v_def) = 0
     OR position('pm.instructions ~* ''sin recortar''' IN v_def) = 0
     OR position('pm.instructions ~* ''pantalla de confirmación''' IN v_def) > 0 THEN
    RAISE EXCEPTION 'La validación de métodos CUP no coincide con los requisitos confirmados.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- 3) MiTransfer needs a reference; iPhone must have none. EnZona and
-- Transfermóvil keep their existing 8-32 alphanumeric reference validation.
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
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('El número de transferencia MiTransfer es obligatorio.' IN v_def) = 0
     OR position('iPhone no solicita número de transferencia.' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación de referencias de submit_payment_proof.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- 4) Database trigger: MiTransfer requires a reference before review; iPhone
-- rejects any reference. All three manual methods still require a real stored
-- proof and are confirmed only by an authenticated administrator.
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
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('coalesce(NEW.payment_submethod,''transfermovil'') = ''mitransfer''' IN v_def) = 0
     OR position('coalesce(NEW.payment_submethod,''transfermovil'') = ''banca_remota''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación final de referencias en guard_order_status_update.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- 5) Seed the payment instructions exactly as confirmed by the owner.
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
