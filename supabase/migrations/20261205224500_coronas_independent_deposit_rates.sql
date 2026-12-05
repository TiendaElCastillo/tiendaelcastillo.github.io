-- Separate Coronas deposit conversion from game catalog wholesale pricing.
-- Existing wallet deposits keep their stored exchange_rate and credited_amount.

ALTER TABLE public.wallet_settings
  ADD COLUMN IF NOT EXISTS cup_per_corona numeric(18,4) NOT NULL DEFAULT 1170
    CHECK (cup_per_corona > 0),
  ADD COLUMN IF NOT EXISTS mobile_units_per_corona integer NOT NULL DEFAULT 310
    CHECK (mobile_units_per_corona > 0);

COMMENT ON COLUMN public.wallet_settings.cup_per_corona IS
  'CUP required for 1 Corona. Independent from the game catalog USDT/CUP wholesale rate.';
COMMENT ON COLUMN public.wallet_settings.mobile_units_per_corona IS
  'Whole mobile-balance units required for 1 Corona. Independent from the game catalog acquisition cost.';

UPDATE public.wallet_settings
SET cup_per_corona = 1170,
    mobile_units_per_corona = 310,
    updated_at = now()
WHERE id = 1;

CREATE OR REPLACE FUNCTION private.get_wallet_deposit_settings()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_settings public.wallet_settings%rowtype;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión para consultar las formas de recarga.';
  END IF;

  SELECT *
  INTO v_settings
  FROM public.wallet_settings
  WHERE id = 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La configuración de Coronas no está disponible.';
  END IF;

  RETURN jsonb_build_object(
    'cup_per_corona', v_settings.cup_per_corona,
    'mobile_units_per_corona', v_settings.mobile_units_per_corona,
    'usdt_network', v_settings.usdt_network,
    'usdt_address', v_settings.usdt_address,
    -- Compatibility aliases for customers whose phones still have the previous cached page.
    'cup_per_usd', v_settings.cup_per_corona,
    'mobile_credit_units', v_settings.mobile_units_per_corona,
    'mobile_cost_cup', v_settings.cup_per_corona
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.validate_wallet_deposit_request()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_settings public.wallet_settings%rowtype;
  v_rate numeric(18,4);
  v_units_per_corona numeric(18,4);
BEGIN
  IF auth.uid() IS NULL OR NEW.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'No autorizado para crear esta recarga.';
  END IF;

  SELECT *
  INTO v_settings
  FROM public.wallet_settings
  WHERE id = 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La configuración de Coronas no está disponible.';
  END IF;

  v_rate := v_settings.cup_per_corona;
  v_units_per_corona := v_settings.mobile_units_per_corona;

  IF v_rate IS NULL OR v_rate <= 0 THEN
    RAISE EXCEPTION 'La tasa CUP por Corona no está configurada.';
  END IF;

  IF v_units_per_corona IS NULL OR v_units_per_corona <= 0 THEN
    RAISE EXCEPTION 'La conversión de saldo móvil no está configurada.';
  END IF;

  IF NEW.amount IS NULL OR NEW.amount <= 0 THEN
    RAISE EXCEPTION 'El importe debe ser mayor que cero.';
  END IF;

  IF NEW.payment_method = 'Transferencia CUP' AND NEW.currency = 'CUP' THEN
    IF NEW.amount <> trunc(NEW.amount) THEN
      RAISE EXCEPTION 'La transferencia CUP debe indicarse en pesos enteros.';
    END IF;
    IF NEW.amount < v_rate THEN
      RAISE EXCEPTION 'La recarga mínima es 1 Corona: % CUP al cambio actual.', ceil(v_rate);
    END IF;

    NEW.exchange_rate := v_rate;
    NEW.credited_amount := floor((NEW.amount / v_rate) * 100) / 100;
    NEW.network := NULL;
    NEW.txid := NULL;
    NEW.recipient_address := NULL;

  ELSIF NEW.payment_method = 'USDT' AND NEW.currency = 'USDT' THEN
    IF NEW.amount < 1 THEN
      RAISE EXCEPTION 'La recarga mínima es 1 USDT, equivalente a 1 Corona.';
    END IF;
    IF lower(coalesce(v_settings.usdt_network, '')) NOT IN ('bnb smart chain (bep20)', 'bep20')
       OR coalesce(v_settings.usdt_address, '') !~* '^0x[a-f0-9]{40}$' THEN
      RAISE EXCEPTION 'La recarga USDT no está configurada correctamente. No envíes fondos.';
    END IF;

    NEW.exchange_rate := 1;
    NEW.credited_amount := floor(NEW.amount * 10000) / 10000;
    NEW.network := 'BNB Smart Chain (BEP20)';
    NEW.recipient_address := v_settings.usdt_address;

  ELSIF NEW.payment_method = 'Saldo móvil' AND NEW.currency = 'MOBILE' THEN
    IF NEW.amount <> trunc(NEW.amount) THEN
      RAISE EXCEPTION 'El saldo móvil debe indicarse en unidades enteras.';
    END IF;
    IF NEW.amount < ceil(v_units_per_corona) THEN
      RAISE EXCEPTION 'La recarga mínima es % unidades de saldo móvil, equivalentes a 1 Corona.', ceil(v_units_per_corona);
    END IF;

    NEW.exchange_rate := v_units_per_corona;
    NEW.credited_amount := floor((NEW.amount / v_units_per_corona) * 100) / 100;
    NEW.network := NULL;
    NEW.txid := NULL;
    NEW.recipient_address := NULL;

  ELSE
    RAISE EXCEPTION 'Método o moneda de recarga no válido.';
  END IF;

  IF coalesce(NEW.credited_amount, 0) < 1 THEN
    RAISE EXCEPTION 'La recarga debe acreditar al menos 1 Corona.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.payment_methods pm
    WHERE pm.name = NEW.payment_method
      AND pm.active IS TRUE
      AND nullif(trim(pm.instructions), '') IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Este método de recarga no está habilitado o no tiene instrucciones.';
  END IF;

  NEW.status := 'pending';
  NEW.proof_path := NULL;
  NEW.payment_reference := NULL;
  NEW.sender_phone := NULL;
  NEW.admin_notes := NULL;
  NEW.reviewed_at := NULL;
  NEW.reviewed_by := NULL;
  NEW.created_at := now();

  RETURN NEW;
END;
$function$;
