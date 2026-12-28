BEGIN;

-- The reservation RPC may already have the expanded list in staging while
-- production still has the older list.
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

-- Keep Transfermóvil's automatic branch exactly as it is. Replace only the
-- manual CASE branches in the two payment-configuration guards, regardless of
-- whether this schema currently contains EnZona/iPhone CASE branches or not.
DO $migration$
DECLARE
  v_def text;
  v_allowed_old text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''banca_remota'')';
  v_allowed_new text := 'p_payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')';
  v_case_search integer := 1;
  v_case_rel integer;
  v_case_pos integer;
  v_transfer_rel integer;
  v_after_transfer integer;
  v_enzo_rel integer;
  v_mi_rel integer;
  v_branch_rel integer;
  v_branch_pos integer;
  v_else_rel integer;
  v_manual text;
  v_cases_seen integer := 0;
  v_enzo text;
  v_iphone text;
  v_mi text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  IF position(v_allowed_old IN v_def) > 0 THEN
    v_def := replace(v_def,v_allowed_old,v_allowed_new);
  ELSIF position(v_allowed_new IN v_def) = 0 THEN
    RAISE EXCEPTION 'La lista de submétodos de create_direct_order_with_payment_proof no coincide con una versión conocida.';
  END IF;

  v_enzo := $branch$
WHEN 'enzona' THEN
          pm.instructions ~* 'enzona'
          AND pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
          AND regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})'))[1], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          AND pm.instructions ~* 'n[uú]mero de transferencia'
          AND pm.instructions ~* 'captura'
          AND pm.instructions ~* 'sin recortar'
$branch$;
  v_iphone := $branch$
WHEN 'banca_remota' THEN
          pm.instructions ~* '(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}'
          AND pm.instructions ~* 'captura'
$branch$;
  v_mi := $branch$
WHEN 'mitransfer' THEN
          regexp_replace(coalesce((regexp_match(pm.instructions, '(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})'))[3], ''), '[^0-9]', '', 'g') ~ '^(53)?[56][0-9]{7}$'
          AND pm.instructions ~* 'n[uú]mero de transferencia'
          AND pm.instructions ~* 'captura'
$branch$;
  v_manual := v_enzo || chr(10) || '        ' || v_iphone || chr(10) || '        ' || v_mi || chr(10) || '        ';

  LOOP
    v_case_rel := strpos(substring(v_def from v_case_search),'AND CASE p_payment_submethod');
    EXIT WHEN v_case_rel = 0;
    v_case_pos := v_case_search + v_case_rel - 1;

    v_transfer_rel := strpos(substring(v_def from v_case_pos),'WHEN ''transfermovil'' THEN');
    IF v_transfer_rel = 0 THEN
      RAISE EXCEPTION 'No se encontró la rama Transfermóvil dentro de la validación de configuración.';
    END IF;
    v_after_transfer := v_case_pos + v_transfer_rel - 1 + length('WHEN ''transfermovil'' THEN');

    v_enzo_rel := strpos(substring(v_def from v_after_transfer),'WHEN ''enzona'' THEN');
    v_mi_rel := strpos(substring(v_def from v_after_transfer),'WHEN ''mitransfer'' THEN');

    IF v_enzo_rel = 0 AND v_mi_rel = 0 THEN
      RAISE EXCEPTION 'No se encontró el inicio de las validaciones manuales después de Transfermóvil.';
    ELSIF v_enzo_rel = 0 THEN
      v_branch_rel := v_mi_rel;
    ELSIF v_mi_rel = 0 THEN
      v_branch_rel := v_enzo_rel;
    ELSE
      v_branch_rel := least(v_enzo_rel,v_mi_rel);
    END IF;

    v_branch_pos := v_after_transfer + v_branch_rel - 1;
    v_else_rel := strpos(substring(v_def from v_branch_pos),'ELSE TRUE');
    IF v_else_rel = 0 THEN
      RAISE EXCEPTION 'No se encontró el cierre de la validación de configuración CUP.';
    END IF;

    v_def := overlay(v_def placing v_manual from v_branch_pos for v_else_rel - 1);
    v_cases_seen := v_cases_seen + 1;
    v_case_search := v_branch_pos + length(v_manual) + 1;
  END LOOP;

  IF v_cases_seen = 0 THEN
    RAISE EXCEPTION 'No se encontraron validaciones CASE de submétodos CUP en el RPC de creación.';
  END IF;

  IF position(v_allowed_new IN v_def) = 0
     OR position('sin recortar' IN v_def) = 0
     OR position('n[uú]mero de transferencia' IN v_def) = 0
     OR position('WHEN ''banca_remota'' THEN' IN v_def) = 0 THEN
    RAISE EXCEPTION 'La validación de métodos CUP no coincide con los requisitos confirmados.';
  END IF;

  EXECUTE v_def;
END
$migration$;

-- EnZona and MiTransfer require a transfer code; iPhone deliberately does not.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('private.submit_payment_proof(uuid,text,text,text,numeric)'::regprocedure) INTO v_def;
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

-- Final status guard: enforce the same reference requirements on the database.
-- The existing manual administrator confirmation policy is not changed.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef('public.guard_order_status_update()'::regprocedure) INTO v_def;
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

-- Configure the owner-confirmed destinations and customer instructions.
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
