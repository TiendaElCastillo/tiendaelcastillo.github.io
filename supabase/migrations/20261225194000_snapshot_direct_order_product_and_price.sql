DO $migration$
DECLARE
  v_def text;
  v_start integer;
  v_end integer;
  v_marker text;
  v_check text;
  v_insert text;
BEGIN
  -- Legacy 9-argument overload remains Transfermóvil-compatible for CUP.
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text)'::regprocedure
  ) INTO v_def;

  v_marker:=E'  IF v_draft.state <> ''ready'' OR v_draft.expires_at <= now() THEN';
  IF position(v_marker in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el control de expiración del comprobante (legacy).'; END IF;

  v_check:=E'  IF NOT EXISTS (\n' ||
    E'    SELECT 1 FROM public.payment_methods pm\n' ||
    E'    WHERE pm.name = CASE WHEN p_payment_method = ''Transferencia CUP'' THEN ''Transferencia CUP'' ELSE p_payment_method END\n' ||
    E'      AND pm.active IS TRUE\n' ||
    E'      AND length(btrim(coalesce(pm.instructions,''''))) > 0\n' ||
    E'  ) THEN\n' ||
    E'    RAISE EXCEPTION ''La forma de pago no está configurada o fue desactivada por la tienda.'';\n' ||
    E'  END IF;\n\n';

  v_def:=replace(v_def,v_marker,v_check||v_marker);

  v_start:=position('    INSERT INTO public.orders (' in v_def);
  v_end:=position(E'\n\n    v_created := true;' in substring(v_def from v_start));
  IF v_start=0 OR v_end=0 THEN RAISE EXCEPTION 'No se encontró el INSERT de orders (legacy).'; END IF;
  v_end:=v_start+v_end-1;

  v_insert:=E'    INSERT INTO public.orders (\n' ||
    E'      id, user_id, game, package_name, price, payment_source,\n' ||
    E'      product_id, player_id, player_name, payment_method, payment_submethod,\n' ||
    E'      status, provider_product_id, provider_region, player_id_validation_token,\n' ||
    E'      privacy_consent_at, privacy_policy_version\n' ||
    E'    )\n' ||
    E'    SELECT\n' ||
    E'      p_order_id, v_uid, p.game, p.name,\n' ||
    E'      CASE p_payment_method WHEN ''Transferencia CUP'' THEN p.price_transfer WHEN ''Saldo móvil'' THEN p.price_mobile WHEN ''USDT'' THEN p.price_usdt ELSE NULL END,\n' ||
    E'      ''direct'', p_product_id, btrim(p_player_id),\n' ||
    E'      nullif(btrim(coalesce(p_player_name, '''')), ''''),\n' ||
    E'      p_payment_method,\n' ||
    E'      CASE WHEN p_payment_method = ''Transferencia CUP'' THEN ''transfermovil'' ELSE NULL END,\n' ||
    E'      ''pending'', p.provider_product_id, p.provider_region, p_player_id_validation_token,\n' ||
    E'      now(), left(coalesce(p_privacy_policy_version, ''2026-11-06-v1''), 64)\n' ||
    E'    FROM public.products p\n' ||
    E'    WHERE p.id = p_product_id\n' ||
    E'      AND p.active IS TRUE\n' ||
    E'      AND p.storefront_visible IS TRUE\n' ||
    E'      AND CASE p_payment_method WHEN ''Transferencia CUP'' THEN p.price_transfer WHEN ''Saldo móvil'' THEN p.price_mobile WHEN ''USDT'' THEN p.price_usdt ELSE NULL END > 0;\n' ||
    E'    IF NOT FOUND THEN\n' ||
    E'      RAISE EXCEPTION ''El producto ya no está disponible o no tiene precio válido para este método.'';\n' ||
    E'    END IF;';

  v_def:=substring(v_def from 1 for v_start-1)||v_insert||substring(v_def from v_end+1);
  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
  v_start integer;
  v_end integer;
  v_marker text;
  v_check text;
  v_insert text;
BEGIN
  -- Submethod-aware 10-argument overload.
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_marker:=E'  IF v_draft.state <> ''ready'' OR v_draft.expires_at <= now() THEN';
  IF position(v_marker in v_def)=0 THEN RAISE EXCEPTION 'No se encontró el control de expiración del comprobante (CUP).'; END IF;

  v_check:=E'  IF NOT EXISTS (\n' ||
    E'    SELECT 1 FROM public.payment_methods pm\n' ||
    E'    WHERE pm.name = CASE p_payment_submethod\n' ||
    E'      WHEN ''transfermovil'' THEN ''Transferencia CUP''\n' ||
    E'      WHEN ''enzona'' THEN ''EnZona''\n' ||
    E'      WHEN ''mitransfer'' THEN ''Bolsa MiTransfer''\n' ||
    E'      WHEN ''hipone'' THEN ''Hipone''\n' ||
    E'      ELSE NULL\n' ||
    E'    END\n' ||
    E'      AND pm.active IS TRUE\n' ||
    E'      AND length(btrim(coalesce(pm.instructions,''''))) > 0\n' ||
    E'  ) THEN\n' ||
    E'    RAISE EXCEPTION ''El submétodo CUP no está configurado o fue desactivado por la tienda.'';\n' ||
    E'  END IF;\n\n';

  v_def:=replace(v_def,v_marker,v_check||v_marker);

  v_start:=position('    INSERT INTO public.orders (' in v_def);
  v_end:=position(E'\n\n    v_created := true;' in substring(v_def from v_start));
  IF v_start=0 OR v_end=0 THEN RAISE EXCEPTION 'No se encontró el INSERT de orders (CUP).'; END IF;
  v_end:=v_start+v_end-1;

  v_insert:=E'    INSERT INTO public.orders (\n' ||
    E'      id, user_id, game, package_name, price, payment_source,\n' ||
    E'      product_id, player_id, player_name, payment_method, payment_submethod,\n' ||
    E'      status, provider_product_id, provider_region, player_id_validation_token,\n' ||
    E'      privacy_consent_at, privacy_policy_version\n' ||
    E'    )\n' ||
    E'    SELECT\n' ||
    E'      p_order_id, v_uid, p.game, p.name,\n' ||
    E'      CASE p_payment_method WHEN ''Transferencia CUP'' THEN p.price_transfer WHEN ''Saldo móvil'' THEN p.price_mobile WHEN ''USDT'' THEN p.price_usdt ELSE NULL END,\n' ||
    E'      ''direct'', p_product_id, btrim(p_player_id),\n' ||
    E'      nullif(btrim(coalesce(p_player_name, '''')), ''''),\n' ||
    E'      p_payment_method, p_payment_submethod,\n' ||
    E'      ''pending'', p.provider_product_id, p.provider_region, p_player_id_validation_token,\n' ||
    E'      now(), left(coalesce(p_privacy_policy_version, ''2026-11-06-v1''), 64)\n' ||
    E'    FROM public.products p\n' ||
    E'    WHERE p.id = p_product_id\n' ||
    E'      AND p.active IS TRUE\n' ||
    E'      AND p.storefront_visible IS TRUE\n' ||
    E'      AND CASE p_payment_method WHEN ''Transferencia CUP'' THEN p.price_transfer WHEN ''Saldo móvil'' THEN p.price_mobile WHEN ''USDT'' THEN p.price_usdt ELSE NULL END > 0;\n' ||
    E'    IF NOT FOUND THEN\n' ||
    E'      RAISE EXCEPTION ''El producto ya no está disponible o no tiene precio válido para este método.'';\n' ||
    E'    END IF;';

  v_def:=substring(v_def from 1 for v_start-1)||v_insert||substring(v_def from v_end+1);
  EXECUTE v_def;
END
$migration$;
