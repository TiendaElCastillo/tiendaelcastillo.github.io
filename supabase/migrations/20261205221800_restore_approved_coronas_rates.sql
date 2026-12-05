-- Restore the approved Coronas deposit rates.
-- Keep the game catalog's wholesale pricing entirely unchanged.
-- Existing wallet deposit rows retain their stored exchange_rate and credited_amount.

ALTER TABLE public.wallet_settings
  ALTER COLUMN cup_per_corona SET DEFAULT 1200,
  ALTER COLUMN mobile_units_per_corona SET DEFAULT 320;

UPDATE public.wallet_settings
SET cup_per_corona = 1200,
    mobile_units_per_corona = 320,
    updated_at = now()
WHERE id = 1;
