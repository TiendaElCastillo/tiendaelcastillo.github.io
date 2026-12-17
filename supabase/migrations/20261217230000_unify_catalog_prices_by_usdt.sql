-- Use one USDT selling price as the source of truth for every provider-backed product.
-- CUP and mobile balance are conversions of that same retail USDT amount.

ALTER TABLE public.pricing_settings
  ALTER COLUMN rounding_cup SET DEFAULT 1,
  ALTER COLUMN mobile_markup_percent SET DEFAULT 13,
  ALTER COLUMN booyah_markup_percent SET DEFAULT 13;

COMMENT ON COLUMN public.pricing_settings.mobile_markup_percent IS
  'Deprecated compatibility field. Product pricing uses markup_percent only.';
COMMENT ON COLUMN public.pricing_settings.booyah_markup_percent IS
  'Deprecated compatibility field. Pase Booyah uses the same markup_percent as every product.';
COMMENT ON COLUMN public.pricing_settings.rounding_cup IS
  'CUP whole-unit rounding. Set to 1 to preserve equivalence with the USDT retail price.';

UPDATE public.pricing_settings
SET usdt_cup_rate = 1200,
    markup_percent = 13,
    rounding_cup = 1,
    mobile_units_per_usdt = 255,
    mobile_markup_percent = 13,
    booyah_markup_percent = 13,
    updated_at = now()
WHERE id = 1;

CREATE OR REPLACE FUNCTION private.apply_product_usdt_equivalence()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rate numeric;
  v_markup numeric;
  v_mobile_units numeric;
BEGIN
  -- Products without a USD provider cost remain manually priced.
  IF NEW.provider_cost IS NULL
     OR NEW.provider_cost <= 0
     OR upper(coalesce(NEW.provider_currency, '')) <> 'USD' THEN
    RETURN NEW;
  END IF;

  SELECT ps.usdt_cup_rate, ps.markup_percent, ps.mobile_units_per_usdt
    INTO v_rate, v_markup, v_mobile_units
  FROM public.pricing_settings ps
  WHERE ps.id = 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'pricing_settings_missing';
  END IF;

  IF v_rate <= 0 OR v_markup < 0 OR v_mobile_units <= 0 THEN
    RAISE EXCEPTION 'invalid_unified_pricing_settings';
  END IF;

  -- One retail price in USDT: wholesale cost + the single general markup,
  -- rounded upward to cents. Every payment method derives from this value.
  NEW.price_usdt := ceil(NEW.provider_cost * (1 + v_markup / 100) * 100) / 100;
  NEW.price_transfer := ceil(NEW.price_usdt * v_rate);
  NEW.price_mobile := ceil(NEW.price_usdt * v_mobile_units);

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS products_apply_usdt_equivalence ON public.products;
CREATE TRIGGER products_apply_usdt_equivalence
BEFORE INSERT OR UPDATE ON public.products
FOR EACH ROW
EXECUTE FUNCTION private.apply_product_usdt_equivalence();

CREATE OR REPLACE FUNCTION private.reprice_products_after_pricing_settings_change()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.usdt_cup_rate IS DISTINCT FROM NEW.usdt_cup_rate
     OR OLD.markup_percent IS DISTINCT FROM NEW.markup_percent
     OR OLD.mobile_units_per_usdt IS DISTINCT FROM NEW.mobile_units_per_usdt THEN
    -- The products trigger recalculates all three prices from provider_cost.
    UPDATE public.products p
    SET provider_cost = p.provider_cost
    WHERE p.provider_cost > 0
      AND upper(coalesce(p.provider_currency, '')) = 'USD';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS pricing_settings_reprice_products ON public.pricing_settings;
CREATE TRIGGER pricing_settings_reprice_products
AFTER UPDATE OF usdt_cup_rate, markup_percent, mobile_units_per_usdt
ON public.pricing_settings
FOR EACH ROW
EXECUTE FUNCTION private.reprice_products_after_pricing_settings_change();

-- Reprice every existing provider-backed product using the same source of truth.
UPDATE public.products p
SET provider_cost = p.provider_cost
WHERE p.provider_cost > 0
  AND upper(coalesce(p.provider_currency, '')) = 'USD';

DO $verification$
DECLARE
  v_mismatches integer;
BEGIN
  SELECT count(*)
    INTO v_mismatches
  FROM public.products p
  CROSS JOIN public.pricing_settings s
  WHERE p.provider_cost > 0
    AND upper(coalesce(p.provider_currency, '')) = 'USD'
    AND (
      p.price_usdt IS DISTINCT FROM ceil(p.provider_cost * (1 + s.markup_percent / 100) * 100) / 100
      OR p.price_transfer IS DISTINCT FROM ceil(p.price_usdt * s.usdt_cup_rate)
      OR p.price_mobile IS DISTINCT FROM ceil(p.price_usdt * s.mobile_units_per_usdt)
    );

  IF v_mismatches <> 0 THEN
    RAISE EXCEPTION 'pricing_equivalence_verification_failed: % products', v_mismatches;
  END IF;
END;
$verification$;
