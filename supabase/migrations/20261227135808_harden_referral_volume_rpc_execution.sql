-- Keep the referral purchase-volume endpoint authenticated while avoiding
-- SECURITY DEFINER on the public RPC wrapper. The private helper accepts no
-- user identifier and always derives the caller from auth.uid().
CREATE OR REPLACE FUNCTION private.wallet_referral_purchase_volume()
RETURNS numeric
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_volume numeric(18,4) := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión.';
  END IF;

  SELECT coalesce(sum(r.package_amount_usd),0)::numeric(18,4)
    INTO v_volume
  FROM private.wallet_referral_order_rewards r
  WHERE r.referrer_user_id = v_uid
    AND r.reversed_at IS NULL;

  RETURN v_volume;
END;
$function$;

REVOKE ALL ON FUNCTION private.wallet_referral_purchase_volume()
  FROM PUBLIC, anon, authenticated;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.wallet_referral_purchase_volume()
  TO authenticated;

CREATE OR REPLACE FUNCTION public.get_wallet_referral_purchase_volume()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path TO ''
AS $function$
  SELECT jsonb_build_object(
    'purchase_volume_usd',
    private.wallet_referral_purchase_volume()
  );
$function$;

REVOKE ALL ON FUNCTION public.get_wallet_referral_purchase_volume()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_wallet_referral_purchase_volume()
  TO authenticated;
