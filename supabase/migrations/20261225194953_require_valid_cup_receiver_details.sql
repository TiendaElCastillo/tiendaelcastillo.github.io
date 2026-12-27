DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  v_old:=E'      AND length(btrim(coalesce(pm.instructions,''''))) > 0';

  -- The 10-argument RPC is the active checkout path: require the actual
  -- destination data for Transfermóvil and MiTransfer, not merely free text.
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la validación de instrucciones del checkout CUP.';
  END IF;

  v_new:=v_old ||
    E'\n      AND CASE p_payment_submethod\n' ||
    E'        WHEN ''transfermovil'' THEN\n' ||
    E'          pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''\n' ||
    E'          AND regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})''))[1], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''\n' ||
    E'        WHEN ''mitransfer'' THEN\n' ||
    E'          regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)(n[uú]mero|telefono|teléfono)([[:space:]]+de destino)?[[:space:]]*:?[[:space:]]*([+]?[0-9][0-9[:space:]-]{7,})''))[3], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''\n' ||
    E'        ELSE TRUE\n' ||
    E'      END';

  v_def:=replace(v_def,v_old,v_new);
  IF position('WHEN ''transfermovil'' THEN' in v_def)=0
     OR position('WHEN ''mitransfer'' THEN' in v_def)=0 THEN
    RAISE EXCEPTION 'No se pudieron instalar las validaciones CUP por submétodo.';
  END IF;
  EXECUTE v_def;

  -- Preserve safety for the legacy 9-argument overload, which is
  -- Transfermóvil-only and remains available for older clients.
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text)'::regprocedure
  ) INTO v_def;

  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la validación de instrucciones del checkout CUP antiguo.';
  END IF;

  v_new:=v_old ||
    E'\n      AND CASE WHEN p_payment_method = ''Transferencia CUP'' THEN\n' ||
    E'        pm.instructions ~* ''(cuenta|tarjeta)([[:space:]]+(bancaria|receptora|de[[:space:]]+destino|de[[:space:]]+prueba))?[[:space:]]*:?[[:space:]]*[0-9][0-9[:space:]-]{8,}''\n' ||
    E'        AND regexp_replace(coalesce((regexp_match(pm.instructions, ''(?i)m[oó]vil a confirmar[^+0-9]*([+]?[0-9][0-9[:space:]-]{7,})''))[1], ''''), ''[^0-9]'', '''', ''g'') ~ ''^(53)?[56][0-9]{7}$''\n' ||
    E'      ELSE TRUE END';

  v_def:=replace(v_def,v_old,v_new);
  IF position('pm.instructions ~*' in v_def)=0
     OR position('^(53)?[56][0-9]{7}$' in v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo proteger el checkout CUP antiguo.';
  END IF;
  EXECUTE v_def;
END
$migration$;
