-- Canonical identifier for the fourth CUP submethod.
-- The customer-facing label remains "iPhone"; the internal identifier describes
-- the actual Banca Remota / USSD payment route.
DO $migration$
DECLARE
  v_has_column boolean;
  v_has_legacy_name boolean;
  v_has_canonical_name boolean;
  v_function record;
  v_definition text;
BEGIN
  IF to_regclass('public.orders') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema='public' AND table_name='orders' AND column_name='payment_submethod'
    ) INTO v_has_column;
    IF v_has_column THEN
      ALTER TABLE public.orders DROP CONSTRAINT IF EXISTS orders_payment_submethod_check;
      UPDATE public.orders
      SET payment_submethod='banca_remota'
      WHERE payment_submethod='hipone';
      ALTER TABLE public.orders
        ADD CONSTRAINT orders_payment_submethod_check
        CHECK (payment_submethod IS NULL OR payment_submethod IN
          ('transfermovil','enzona','mitransfer','banca_remota'));
      COMMENT ON COLUMN public.orders.payment_submethod IS
        'CUP submethod: transfermovil, enzona, mitransfer or banca_remota. Transfermóvil is the legacy default for NULL.';
    END IF;
  END IF;

  IF to_regclass('private.direct_order_proof_uploads') IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM information_schema.columns
      WHERE table_schema='private' AND table_name='direct_order_proof_uploads' AND column_name='payment_submethod'
    ) INTO v_has_column;
    IF v_has_column THEN
      ALTER TABLE private.direct_order_proof_uploads
        DROP CONSTRAINT IF EXISTS direct_order_proof_uploads_payment_submethod_check;
      UPDATE private.direct_order_proof_uploads
      SET payment_submethod='banca_remota'
      WHERE payment_submethod='hipone';
      ALTER TABLE private.direct_order_proof_uploads
        ADD CONSTRAINT direct_order_proof_uploads_payment_submethod_check
        CHECK (payment_submethod IS NULL OR payment_submethod IN
          ('transfermovil','enzona','mitransfer','banca_remota'));
    END IF;
  END IF;

  IF to_regclass('public.payment_methods') IS NOT NULL
     AND EXISTS (
       SELECT 1 FROM information_schema.columns
       WHERE table_schema='public' AND table_name='payment_methods' AND column_name='name'
     ) THEN
    SELECT EXISTS (SELECT 1 FROM public.payment_methods WHERE name='Hipone'),
           EXISTS (SELECT 1 FROM public.payment_methods WHERE name='iPhone')
    INTO v_has_legacy_name, v_has_canonical_name;

    IF v_has_legacy_name AND v_has_canonical_name THEN
      RAISE EXCEPTION
        'Existen configuraciones duplicadas Hipone e iPhone. Resuélvelas sin perder instrucciones antes de renombrar.';
    ELSIF v_has_legacy_name THEN
      UPDATE public.payment_methods SET name='iPhone' WHERE name='Hipone';
    END IF;
  END IF;

  -- Update deployed database routines in place. No public API signatures change.
  FOR v_function IN
    SELECT p.oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private')
      AND p.prokind IN ('f','p')
      AND lower(pg_get_functiondef(p.oid)) LIKE '%hipone%'
    ORDER BY n.nspname, p.proname, p.oid
  LOOP
    v_definition := pg_get_functiondef(v_function.oid);
    v_definition := replace(v_definition, 'hipone', 'banca_remota');
    v_definition := replace(v_definition, 'Hipone', 'iPhone');
    EXECUTE v_definition;
  END LOOP;

  IF EXISTS (
    SELECT 1
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private')
      AND p.prokind IN ('f','p')
      AND lower(pg_get_functiondef(p.oid)) LIKE '%hipone%'
  ) THEN
    RAISE EXCEPTION 'Quedaron funciones con el identificador CUP obsoleto hipone.';
  END IF;
END
$migration$;
