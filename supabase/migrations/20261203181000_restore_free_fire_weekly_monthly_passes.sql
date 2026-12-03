-- Republish only Free Fire's standard weekly pass and monthly card when
-- the provider has synced them recently and confirms LATAM, stock and ID validation.
-- Keep the basic weekly pass disabled and unpublished.

DO $migration$
DECLARE
  v_weekly_id uuid := 'ba059582-e1b0-4e1b-b1f6-14ff9fc8d450';
  v_monthly_id uuid := 'd264d95e-dff1-4360-991a-df716e5f99fa';
  v_basic_id uuid := '4a08103c-b0f1-4e92-840d-04abd2fb7dbb';
  v_eligible_count integer;
  v_updated_count integer;
  v_hidden_count integer;
BEGIN
  SELECT count(*)
    INTO v_eligible_count
  FROM public.products p
  WHERE p.id = ANY (ARRAY[v_weekly_id, v_monthly_id])
    AND p.game = 'Free Fire'
    AND p.provider_region = 'LATAM'
    AND p.provider_currency = 'USD'
    AND p.provider_product_id IS NOT NULL
    AND p.active IS TRUE
    AND p.provider_status = 'active'
    AND p.provider_in_stock IS TRUE
    AND p.provider_validation_supported IS TRUE
    AND p.provider_requires_target IS TRUE
    AND p.provider_target_fields = '["player_id"]'::jsonb
    AND jsonb_array_length(p.provider_target_schema) = 1
    AND p.provider_target_schema @> '[{"key":"player_id","type":"text"}]'::jsonb
    AND p.provider_synced_at >= now() - interval '24 hours'
    AND p.price_transfer > 0
    AND p.price_mobile > 0
    AND p.price_usdt > 0
    AND translate(lower(coalesce(p.name, '')), 'áéíóúü', 'aeiouu') ~
      CASE WHEN p.id = v_weekly_id THEN '(semanal|weekly)' ELSE '(mensual|monthly)' END
    AND translate(lower(coalesce(p.name, '')), 'áéíóúü', 'aeiouu') !~ '(basico|basic|level up|subida de nivel|mejora de nivel)';

  IF v_eligible_count <> 2 THEN
    RAISE EXCEPTION
      'Pases Free Fire no publicados: se esperaban dos productos LATAM activos, en stock y validados recientemente; cumplen %.',
      v_eligible_count;
  END IF;

  UPDATE public.products
     SET active = TRUE,
         storefront_visible = TRUE
   WHERE id = ANY (ARRAY[v_weekly_id, v_monthly_id])
     AND game = 'Free Fire'
     AND provider_region = 'LATAM'
     AND provider_currency = 'USD'
     AND provider_product_id IS NOT NULL
     AND provider_status = 'active'
     AND provider_in_stock IS TRUE
     AND provider_validation_supported IS TRUE
     AND provider_requires_target IS TRUE
     AND provider_target_fields = '["player_id"]'::jsonb
     AND jsonb_array_length(provider_target_schema) = 1
     AND provider_target_schema @> '[{"key":"player_id","type":"text"}]'::jsonb
     AND provider_synced_at >= now() - interval '24 hours'
     AND price_transfer > 0
     AND price_mobile > 0
     AND price_usdt > 0;

  GET DIAGNOSTICS v_updated_count = ROW_COUNT;
  IF v_updated_count <> 2 THEN
    RAISE EXCEPTION 'Publicación incompleta: se actualizaron % de 2 pases.', v_updated_count;
  END IF;

  UPDATE public.products
     SET active = FALSE,
         storefront_visible = FALSE
   WHERE id = v_basic_id
     AND game = 'Free Fire';

  GET DIAGNOSTICS v_hidden_count = ROW_COUNT;
  IF v_hidden_count <> 1 THEN
    RAISE EXCEPTION 'No se pudo mantener oculto el pase semanal básico: filas actualizadas %.', v_hidden_count;
  END IF;
END;
$migration$;
