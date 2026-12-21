-- Require direct-payment orders to use the proof-first atomic RPC.
-- Authenticated clients must not insert rows into public.orders directly.
-- The private SECURITY DEFINER functions remain the only customer-facing
-- paths that create orders: direct orders after verifying Storage, and Coronas
-- orders after validating and charging the wallet.

REVOKE INSERT ON TABLE public.orders FROM authenticated;

DO $migration$
DECLARE
  v_columns text;
BEGIN
  SELECT string_agg(format('%I', column_name), ', ' ORDER BY ordinal_position)
    INTO v_columns
  FROM information_schema.columns
  WHERE table_schema = 'public'
    AND table_name = 'orders';

  IF v_columns IS NOT NULL THEN
    EXECUTE format(
      'REVOKE INSERT (%s) ON TABLE public.orders FROM authenticated',
      v_columns
    );
  END IF;
END;
$migration$;

DROP POLICY IF EXISTS "Pedidos: insertar propio o admin" ON public.orders;
