-- EnZona manual review still needs enough checkout receiver data to identify
-- the beneficiary and to make the operator's bank-ledger check unambiguous.
-- A sender-side EnZona SMS/screenshot is not proof of merchant credit.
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
    RAISE EXCEPTION 'No se encontró el bloque MiTransfer en la validación de destinatarios CUP.';
  END IF;

  v_insert :=
    E'        WHEN ''enzona'' THEN\n' ||
    E'          pm.instructions ~* ''enzona''\n' ||
    E'          AND pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''\n' ||
    E'          AND regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})''))[1], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''\n' ||
    v_anchor;

  v_def := replace(v_def, v_anchor, v_insert);

  IF position('WHEN ''enzona'' THEN' in v_def) = 0
     OR position('pm.instructions ~* ''enzona''' in v_def) = 0
     OR position('(?i)m[oó]vil a confirmar' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo instalar la validación de destinatario y móvil para EnZona.';
  END IF;

  EXECUTE v_def;
END
$migration$;
