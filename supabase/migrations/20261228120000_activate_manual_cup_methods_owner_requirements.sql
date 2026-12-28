BEGIN;

-- Prepare the proof reservation. Accept either the older production allowlist
-- or the already-expanded staging allowlist; do not loosen any other checks.
DO $migration$
DECLARE
  v_def text;
  v_old text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_new text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';
BEGIN
  SELECT pg_get_functiondef('private.prepare_direct_order_proof(uuid,text,bigint,text)'::regprocedure) INTO v_def;
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position(v_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'La lista de submétodos de prepare_direct_order_proof no coincide con una versión conocida.';
  END IF;
  EXECUTE v_def;
END
$migration$;

-- Align the atomic order-creation RPC with the owner's exact payment instructions.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
  v_mi_anchor text;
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

  v_mi_anchor := 'WHEN ''mitransfer'' THEN' || chr(10) ||
                 '          regexp_replace';

  -- EnZona requires the recipient card, the confirmation mobile, the transfer
  -- reference and a full uncropped proof. Insert the validator if this schema's
  -- function version does not contain an EnZona CASE branch yet.
  v_old := 'WHEN ''enzona'' THEN' || chr(10) ||
           '          pm.instructions ~* ''enzona''' || chr(10) ||
           '          AND pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''' || chr(10) ||
           '          AND regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})''))[1], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''';
  v_new := 'WHEN ''enzona'' THEN' || chr(10) ||
           '          pm.instructions ~* ''enzona''' || chr(10) ||
           '          AND pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''' || chr(10) ||
           '          AND regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})''))[1], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''' || chr(10) ||
           '          AND pm.instructions ~* ''n[uú]mero de transferencia''' || chr(10) ||
           '          AND pm.instructions ~* ''captura''' || chr(10) ||
           '          AND pm.instructions ~* ''sin recortar''';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('pm.instructions ~* ''sin recortar''' IN v_def) = 0 THEN
    IF position(v_mi_anchor IN v_def) = 0 THEN
      RAISE EXCEPTION 'No se encontró el ancla MiTransfer para insertar la validación EnZona.';
    END IF;
    v_def := replace(v_def,v_mi_anchor,v_new || chr(10) || '        ' || v_mi_anchor);
  END IF;

  -- iPhone requires the receiving card in the instructions. The app name and
  -- an exact confirmation-screen description are deliberately not required.
  v_old := 'WHEN ''banca_remota'' THEN' || chr(10) ||
           '          pm.instructions ~* ''(aplicación|app)([[:space:]]+de pago)?[[:space:]]*:?[[:space:]]*[^.;]+''' || chr(10) ||
           '          AND (' || chr(10) ||
           '            pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''' || chr(10) ||
           '            OR regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})''))[3], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''' || chr(10) ||
           '          )' || chr(10) ||
           '          AND pm.instructions ~* ''pantalla de confirmación''' || chr(10) ||
           '          AND pm.instructions ~* ''captura''';
  v_new := 'WHEN ''banca_remota'' THEN' || chr(10) ||
           '          pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''' || chr(10) ||
           '          AND pm.instructions ~* ''captura''';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position(
    'WHEN ''banca_remota'' THEN' || chr(10) ||
    '          pm.instructions ~* ''(cuenta|tarjeta)''' IN v_def
  ) = 0 THEN
    IF position(v_mi_anchor IN v_def) = 0 THEN
      RAISE EXCEPTION 'No se encontró el ancla MiTransfer para insertar la validación iPhone.';
    END IF;
    v_def := replace(v_def,v_mi_anchor,v_new || chr(10) || '        ' || v_mi_anchor);
  END IF;

  -- MiTransfer requires its receiving mobile, transaction number, and proof.
  v_old := 'WHEN ''mitransfer'' THEN' || chr(10) ||
           '          regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})''))[3], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''';
  v_new := v_old || chr(10) ||
           '          AND pm.instructions ~* ''n[uú]mero de transferencia''' || chr(10) ||
           '          AND pm.instructions ~* ''captura''';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('pm.instructions ~* ''n[uú]mero de transferencia''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró una validación de destino conocida para MiTransfer.';
  END IF;

  IF position('p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')' IN v_def) = 0
     OR position('pm.instructions ~* ''n[uú]mero de transferencia''' IN v_def) = 0
     OR position('pm.instructions ~* ''sin recortar''' IN v_def) = 0
     OR position('WHEN ''banca_remota'' THEN' || chr(10) || '          pm.instructions ~* ''(cuenta|tarjeta)''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'La validación de métodos CUP no coincide con los requisitos confirmados.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- MiTransfer needs a transaction reference; iPhone accepts only the proof file.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('private.submit_payment_proof(uuid,text,text,text,numeric)'::regprocedure) INTO v_def;

  v_old := 'IF coalesce(v_order.payment_submethod,''transfermovil'') IN (''mitransfer'',''banca_remota'')' || chr(10) ||
           '       AND v_reference IS NOT NULL AND (length(v_reference)<3 OR length(v_reference)>100) THEN' || chr(10) ||
           '      RAISE EXCEPTION ''La referencia opcional debe tener entre 3 y 100 caracteres.'';' || chr(10) ||
           '    END IF;';
  v_new := 'IF coalesce(v_order.payment_submethod,''transfermovil'') = ''mitransfer''' || chr(10) ||
           '       AND (v_reference IS NULL OR length(v_reference)<3 OR length(v_reference)>100) THEN' || chr(10) ||
           '      RAISE EXCEPTION ''El número de transferencia MiTransfer es obligatorio.'';' || chr(10) ||
           '    END IF;' || chr(10) ||
           '    IF coalesce(v_order.payment_submethod,''transfermovil'') = ''banca_remota''' || chr(10) ||
           '       AND v_reference IS NOT NULL THEN' || chr(10) ||
           '      RAISE EXCEPTION ''iPhone no solicita número de transferencia.'';' || chr(10) ||
           '    END IF;';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('El número de transferencia MiTransfer es obligatorio.' IN v_def) = 0
     OR position('iPhone no solicita número de transferencia.' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación de referencias de submit_payment_proof.';
  END IF;
  EXECUTE v_def;
END
$migration$;

-- Final database guard: required MiTransfer reference, and no iPhone reference.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure) INTO v_def;

  v_old := 'OR (coalesce(NEW.payment_submethod,''transfermovil'') IN (''mitransfer'',''banca_remota'') AND NEW.payment_reference IS NOT NULL AND (length(btrim(NEW.payment_reference))<3 OR length(btrim(NEW.payment_reference))>100))';
  v_new := 'OR (coalesce(NEW.payment_submethod,''transfermovil'') = ''mitransfer'' AND (NEW.payment_reference IS NULL OR length(btrim(NEW.payment_reference))<3 OR length(btrim(NEW.payment_reference))>100))' || chr(10) ||
           '           OR (coalesce(NEW.payment_submethod,''transfermovil'') = ''banca_remota'' AND NEW.payment_reference IS NOT NULL)';
  IF position(v_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_old,v_new);
  ELSIF position('coalesce(NEW.payment_submethod,''transfermovil'') = ''mitransfer''' IN v_def) = 0
     OR position('coalesce(NEW.payment_submethod,''transfermovil'') = ''banca_remota''' IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la validación final de referencias en guard_order_status_update.';
  END IF;
  EXECUTE v_def;
END
$migration$;

-- Seed the three owner-confirmed CUP methods, active for manual review only.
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
