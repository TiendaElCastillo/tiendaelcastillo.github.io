-- Align all payment and game-pricing defaults with the current confirmed rates.
-- Existing wallet deposits and orders keep their historical exchange rates and prices.

ALTER TABLE public.wallet_settings
  ALTER COLUMN cup_per_usd SET DEFAULT 1200,
  ALTER COLUMN cup_per_corona SET DEFAULT 1200,
  ALTER COLUMN mobile_units_per_corona SET DEFAULT 255;

ALTER TABLE public.pricing_settings
  ALTER COLUMN usdt_cup_rate SET DEFAULT 1200,
  ALTER COLUMN markup_percent SET DEFAULT 13,
  ALTER COLUMN rounding_cup SET DEFAULT 10,
  ALTER COLUMN mobile_credit_units SET DEFAULT 255,
  ALTER COLUMN mobile_cost_cup SET DEFAULT 1200,
  ALTER COLUMN mobile_units_per_usdt SET DEFAULT 255,
  ALTER COLUMN mobile_markup_percent SET DEFAULT 8.75,
  ALTER COLUMN booyah_markup_percent SET DEFAULT 7;

UPDATE public.wallet_settings
SET cup_per_usd = 1200,
    cup_per_corona = 1200,
    mobile_units_per_corona = 255,
    updated_at = now()
WHERE id = 1
  AND (
    cup_per_usd IS DISTINCT FROM 1200
    OR cup_per_corona IS DISTINCT FROM 1200
    OR mobile_units_per_corona IS DISTINCT FROM 255
  );

UPDATE public.pricing_settings
SET usdt_cup_rate = 1200,
    markup_percent = 13,
    rounding_cup = 10,
    mobile_credit_units = 255,
    mobile_cost_cup = 1200,
    mobile_units_per_usdt = 255,
    mobile_markup_percent = 8.75,
    booyah_markup_percent = 7,
    updated_at = now()
WHERE id = 1
  AND (
    usdt_cup_rate IS DISTINCT FROM 1200
    OR markup_percent IS DISTINCT FROM 13
    OR rounding_cup IS DISTINCT FROM 10
    OR mobile_credit_units IS DISTINCT FROM 255
    OR mobile_cost_cup IS DISTINCT FROM 1200
    OR mobile_units_per_usdt IS DISTINCT FROM 255
    OR mobile_markup_percent IS DISTINCT FROM 8.75
    OR booyah_markup_percent IS DISTINCT FROM 7
  );
