-- iPhone is a manual CUP method, but it must not be activated with a
-- vague "iPhone" label alone. Require the exact app, the receiving account/
-- phone, and the customer's final confirmation-screen instructions at the
-- database boundary as well as in the admin UI.
DO $migration$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_anchor := E'        WHEN ''mitransfer'' THEN\n';
  IF position(v_anchor in v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el bloque MiTransfer para insertar la validación de iPhone.';
  END IF;

  v_insert :=
    E'        WHEN ''hipone'' THEN\n' ||
    E'          pm.instructions ~* ''(aplicación|app)([[:space:]]+de pago)?[[:space:]]*:?[[:space:]]*[^.;]+''\n' ||
    E'          AND (\n' ||
    E'            pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''\n' ||
    E'            OR regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})''))[3], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''\n' ||
    E'          )\n' ||
    E'          AND pm.instructions ~* ''pantalla de confirmación''\n' ||
    E'          AND pm.instructions ~* ''captura''\n' ||
    v_anchor;

  v_def := replace(v_def, v_anchor, v_insert);

  IF position('WHEN ''hipone'' THEN' in v_def) = 0
     OR position('pantalla de confirmación' in v_def) = 0
     OR position('pm.instructions ~* ''captura''' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo instalar la validación de aplicación, destinatario y pantalla de iPhone.';
  END IF;

  EXECUTE v_def;
END
$migration$;
