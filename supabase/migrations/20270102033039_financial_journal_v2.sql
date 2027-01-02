-- Libro financiero v2: diario multiactivo con valoración funcional en USDT.
-- Aditivo: conserva intacto el sublibro v1 y sus movimientos históricos.
-- No modifica checkout, pedidos, wallet de clientes, precios ni proveedores.
-- Cada asiento v2 se registra con varias líneas nativas y su valoración histórica.

BEGIN;

-- 1) Ampliar el plan de cuentas sin cambiar la semántica de v1.
ALTER TABLE public.owner_financial_accounts
  ADD COLUMN IF NOT EXISTS account_class text NOT NULL DEFAULT 'asset',
  ADD COLUMN IF NOT EXISTS normal_side text NOT NULL DEFAULT 'debit',
  ADD COLUMN IF NOT EXISTS is_posting_enabled boolean NOT NULL DEFAULT true;

UPDATE public.owner_financial_accounts
SET account_class = CASE account_kind
      WHEN 'customer_liability' THEN 'liability'
      WHEN 'expense' THEN 'expense'
      WHEN 'income' THEN 'revenue'
      WHEN 'other' THEN 'unclassified'
      ELSE 'asset'
    END,
    normal_side = CASE
      WHEN account_kind IN ('customer_liability','income') THEN 'credit'
      ELSE 'debit'
    END,
    is_posting_enabled = CASE WHEN account_kind = 'other' THEN false ELSE is_posting_enabled END;

ALTER TABLE public.owner_financial_accounts
  DROP CONSTRAINT IF EXISTS owner_financial_accounts_check,
  DROP CONSTRAINT IF EXISTS owner_financial_accounts_check1,
  DROP CONSTRAINT IF EXISTS owner_financial_accounts_check2,
  DROP CONSTRAINT IF EXISTS owner_financial_accounts_check3;

ALTER TABLE public.owner_financial_accounts
  ADD CONSTRAINT owner_financial_accounts_mobile_kind_v2_check
    CHECK (asset_code <> 'MOBILE' OR account_kind IN ('mobile_credit','customer_liability')),
  ADD CONSTRAINT owner_financial_accounts_corona_kind_v2_check
    CHECK (asset_code <> 'CORONA' OR account_kind = 'customer_liability'),
  ADD CONSTRAINT owner_financial_accounts_liability_kind_v2_check
    CHECK (account_kind <> 'customer_liability' OR asset_code IN ('CUP','MOBILE','QUSD','USDT','CORONA')),
  ADD CONSTRAINT owner_financial_accounts_prepaid_kind_v2_check
    CHECK (account_kind <> 'prepaid_balance' OR asset_code = 'USDT'),
  ADD CONSTRAINT owner_financial_accounts_account_class_check
    CHECK (account_class IN ('asset','liability','equity','revenue','cost_of_sales','expense','clearing','unclassified')),
  ADD CONSTRAINT owner_financial_accounts_normal_side_check
    CHECK (
      (account_class IN ('asset','expense','cost_of_sales','clearing','unclassified') AND normal_side = 'debit')
      OR (account_class IN ('liability','equity','revenue') AND normal_side = 'credit')
    );

-- A v1 transaction remains v1. V2 headers point to the new journal-line table.
ALTER TABLE public.owner_financial_transactions
  ADD COLUMN IF NOT EXISTS ledger_version smallint NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS functional_currency text NOT NULL DEFAULT 'USDT';

ALTER TABLE public.owner_financial_transactions
  DROP CONSTRAINT IF EXISTS owner_financial_transactions_transaction_type_check,
  ADD CONSTRAINT owner_financial_transactions_transaction_type_check
  CHECK (transaction_type IN (
    'opening_balance','income','expense','transfer','conversion','fee',
    'provider_topup','mobile_resale','customer_liability','refund',
    'adjustment','reversal',
    'payment_received','customer_advance','corona_deposit','sale_recognition',
    'provider_cogs','p2p_purchase','p2p_withdrawal','operating_expense',
    'capital_contribution','fx_adjustment'
  )),
  ADD CONSTRAINT owner_financial_transactions_ledger_version_check
  CHECK (ledger_version IN (1,2)),
  ADD CONSTRAINT owner_financial_transactions_functional_currency_check
  CHECK (functional_currency = 'USDT');

CREATE INDEX IF NOT EXISTS owner_financial_transactions_ledger_version_occurred_idx
  ON public.owner_financial_transactions(ledger_version, occurred_at DESC)
  WHERE ledger_version = 2;

-- 2) Journal lines retain native money and the historical conversion evidence.
CREATE TABLE IF NOT EXISTS public.owner_financial_journal_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id uuid NOT NULL
    REFERENCES public.owner_financial_transactions(id) ON DELETE RESTRICT,
  account_id uuid NOT NULL
    REFERENCES public.owner_financial_accounts(id) ON DELETE RESTRICT,
  asset_code text NOT NULL CHECK (asset_code IN ('CUP','MOBILE','QUSD','USDT','CORONA')),
  side text NOT NULL CHECK (side IN ('debit','credit')),
  native_amount numeric(24,8) NOT NULL CHECK (native_amount >= 0),
  fx_rate_to_usdt numeric(24,12) NOT NULL CHECK (fx_rate_to_usdt > 0),
  functional_amount_usdt numeric(36,8)
    GENERATED ALWAYS AS (round(native_amount * fx_rate_to_usdt, 8)) STORED,
  rate_source text NOT NULL CHECK (rate_source IN (
    'base_currency','contractual_parity','actual_transaction',
    'provider_api','owner_observed','market_quote','estimated'
  )),
  rate_quality text NOT NULL CHECK (rate_quality IN ('confirmed','partial','estimated')),
  rate_observed_at timestamptz NOT NULL,
  memo text CHECK (memo IS NULL OR length(memo) <= 240),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (functional_amount_usdt >= 0)
);

CREATE INDEX IF NOT EXISTS owner_financial_journal_entries_account_created_idx
  ON public.owner_financial_journal_entries(account_id, created_at DESC);
CREATE INDEX IF NOT EXISTS owner_financial_journal_entries_transaction_idx
  ON public.owner_financial_journal_entries(transaction_id);
CREATE INDEX IF NOT EXISTS owner_financial_journal_entries_rate_quality_idx
  ON public.owner_financial_journal_entries(rate_quality, rate_observed_at DESC);

ALTER TABLE public.owner_financial_journal_entries ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS owner_financial_journal_entries_admin_select
  ON public.owner_financial_journal_entries;
CREATE POLICY owner_financial_journal_entries_admin_select
  ON public.owner_financial_journal_entries
  FOR SELECT TO authenticated
  USING ((SELECT private.is_admin()));

REVOKE ALL ON TABLE public.owner_financial_journal_entries FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.owner_financial_journal_entries TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_journal_entries TO service_role;

DROP TRIGGER IF EXISTS owner_financial_journal_entries_append_only
  ON public.owner_financial_journal_entries;
CREATE TRIGGER owner_financial_journal_entries_append_only
  BEFORE UPDATE OR DELETE ON public.owner_financial_journal_entries
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_reject_mutation();

-- 3) Extend the account guard so an account's unit/class cannot drift after posting.
CREATE OR REPLACE FUNCTION private.owner_financial_accounts_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_has_entries boolean := false;
BEGIN
  NEW.updated_at := now();
  NEW.updated_by := auth.uid();

  IF TG_OP = 'INSERT' THEN
    -- Existing account-creation UI does not expose accounting classes.
    -- Infer only safe classes from its existing account_kind field.
    IF NEW.account_class = 'asset' AND NEW.account_kind = 'customer_liability' THEN
      NEW.account_class := 'liability';
    ELSIF NEW.account_class = 'asset' AND NEW.account_kind = 'expense' THEN
      NEW.account_class := 'expense';
    ELSIF NEW.account_class = 'asset' AND NEW.account_kind = 'income' THEN
      NEW.account_class := 'revenue';
    ELSIF NEW.account_class = 'asset' AND NEW.account_kind = 'other' THEN
      NEW.account_class := 'unclassified';
      NEW.is_posting_enabled := false;
    END IF;

    NEW.normal_side := CASE
      WHEN NEW.account_class IN ('liability','equity','revenue') THEN 'credit'
      ELSE 'debit'
    END;
    RETURN NEW;
  END IF;

  IF NEW.asset_code IS DISTINCT FROM OLD.asset_code
     OR NEW.account_kind IS DISTINCT FROM OLD.account_kind
     OR NEW.account_class IS DISTINCT FROM OLD.account_class
     OR NEW.normal_side IS DISTINCT FROM OLD.normal_side THEN
    SELECT EXISTS (
      SELECT 1 FROM public.owner_financial_entries e WHERE e.account_id = OLD.id
      UNION ALL
      SELECT 1 FROM public.owner_financial_journal_entries j WHERE j.account_id = OLD.id
    ) INTO v_has_entries;

    IF v_has_entries THEN
      RAISE EXCEPTION 'No puedes cambiar unidad, tipo o clasificación de una cuenta que ya tiene movimientos.';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_accounts_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS owner_financial_accounts_guard ON public.owner_financial_accounts;
CREATE TRIGGER owner_financial_accounts_guard
  BEFORE INSERT OR UPDATE ON public.owner_financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_accounts_guard();

-- 4) Seed accounting categories only; no balances or movements are inserted.
INSERT INTO public.owner_financial_accounts
  (code,name,asset_code,account_kind,account_class,normal_side,is_posting_enabled,
   is_active,is_system,display_order,notes)
VALUES
  ('customer_advance_cup','Anticipos de pedidos - CUP','CUP','customer_liability','liability','credit',true,true,true,110,
   'Dinero recibido por pedidos directos en CUP aún no entregados.'),
  ('customer_advance_mobile','Anticipos de pedidos - Cubacel','MOBILE','customer_liability','liability','credit',true,true,true,120,
   'Saldo móvil recibido por pedidos directos aún no entregados.'),
  ('customer_advance_qusd','Anticipos de pedidos - QUSD','QUSD','customer_liability','liability','credit',true,true,true,130,
   'QUSD recibido por pedidos directos aún no entregados.'),
  ('customer_advance_usdt','Anticipos de pedidos - USDT','USDT','customer_liability','liability','credit',true,true,true,140,
   'USDT recibido por pedidos directos aún no entregados.'),
  ('sales_revenue_usdt','Ingresos por ventas','USDT','income','revenue','credit',true,true,true,210,
   'Ingresos reconocidos al completar la entrega del producto.'),
  ('provider_cogs_usdt','Coste de ventas - proveedor','USDT','expense','cost_of_sales','debit',true,true,true,220,
   'Coste real del paquete consumido en Central One u otro proveedor.'),
  ('payment_fees_usdt','Comisiones de pago y retiro','USDT','expense','expense','debit',true,true,true,230,
   'Comisiones reales de cobro, conversión y retiro valoradas en USDT.'),
  ('promotion_expense_usdt','Bonos y promociones','USDT','expense','expense','debit',true,true,true,240,
   'Contrapartida de bonos de Coronas y promociones concedidas.'),
  ('owner_capital_usdt','Capital del propietario','USDT','other','equity','credit',true,true,true,310,
   'Aportaciones y saldos iniciales del propietario.'),
  ('fx_gain_usdt','Ganancias por cambio','USDT','income','revenue','credit',true,true,true,320,
   'Diferencias positivas documentadas de conversión.'),
  ('fx_loss_usdt','Pérdidas por cambio','USDT','expense','expense','debit',true,true,true,330,
   'Diferencias negativas documentadas de conversión.'),
  ('conversion_clearing_usdt','Cuenta puente de conversiones','USDT','other','clearing','debit',true,true,true,340,
   'Cuenta temporal para conversiones multiactivo que deben quedar conciliadas.')
ON CONFLICT (code) DO NOTHING;

-- 5) Enforce a balanced functional journal at transaction commit.
CREATE OR REPLACE FUNCTION private.owner_financial_assert_journal_balanced()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_transaction_id uuid;
  v_ledger_version smallint;
  v_line_count integer;
  v_debits numeric(40,8);
  v_credits numeric(40,8);
BEGIN
  IF TG_TABLE_NAME = 'owner_financial_transactions' THEN
    v_transaction_id := NEW.id;
  ELSE
    v_transaction_id := NEW.transaction_id;
  END IF;

  SELECT t.ledger_version
    INTO v_ledger_version
  FROM public.owner_financial_transactions t
  WHERE t.id = v_transaction_id;

  IF NOT FOUND OR v_ledger_version <> 2 THEN
    RETURN NULL;
  END IF;

  SELECT count(*)::integer,
         coalesce(sum(j.functional_amount_usdt) FILTER (WHERE j.side='debit'),0),
         coalesce(sum(j.functional_amount_usdt) FILTER (WHERE j.side='credit'),0)
    INTO v_line_count, v_debits, v_credits
  FROM public.owner_financial_journal_entries j
  WHERE j.transaction_id = v_transaction_id;

  IF v_line_count < 2 OR v_debits IS DISTINCT FROM v_credits THEN
    RAISE EXCEPTION 'El asiento financiero v2 debe tener al menos dos líneas y cuadrar exactamente en USDT. Débitos %, créditos %.',
      v_debits, v_credits;
  END IF;

  RETURN NULL;
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_assert_journal_balanced() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS owner_financial_journal_balance_deferred
  ON public.owner_financial_transactions;
CREATE CONSTRAINT TRIGGER owner_financial_journal_balance_deferred
  AFTER INSERT ON public.owner_financial_transactions
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_assert_journal_balanced();

-- 6) The only v2 writer is an admin-only SECURITY DEFINER RPC.
CREATE OR REPLACE FUNCTION private.owner_financial_post_journal_v2(p_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_type text;
  v_description text;
  v_occurred_at timestamptz;
  v_external_source text;
  v_external_reference text;
  v_idempotency_key text;
  v_hash text;
  v_lines jsonb;
  v_line jsonb;
  v_count integer;
  v_account_id uuid;
  v_account public.owner_financial_accounts%rowtype;
  v_asset_code text;
  v_transaction_id uuid;
  v_existing_hash text;
  v_existing_version smallint;
  v_amount numeric(24,8);
  v_rate numeric(24,12);
  v_functional numeric(36,8);
  v_debits numeric(40,8) := 0;
  v_credits numeric(40,8) := 0;
  v_rate_source text;
  v_rate_quality text;
  v_rate_observed_at timestamptz;
  v_metadata jsonb;
BEGIN
  IF v_uid IS NULL OR NOT private.is_admin() THEN
    RAISE EXCEPTION 'Solo el administrador puede contabilizar en el diario financiero v2.'
      USING ERRCODE = '42501';
  END IF;

  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'El asiento enviado no es válido.';
  END IF;
  IF p_payload - ARRAY[
    'transaction_type','description','occurred_at','external_source',
    'external_reference','idempotency_key','lines','metadata'
  ]::text[] <> '{}'::jsonb THEN
    RAISE EXCEPTION 'El asiento contiene campos no admitidos.';
  END IF;

  v_type := p_payload->>'transaction_type';
  v_description := btrim(coalesce(p_payload->>'description',''));
  v_occurred_at := coalesce(nullif(p_payload->>'occurred_at','')::timestamptz, now());
  v_external_source := nullif(btrim(coalesce(p_payload->>'external_source','')), '');
  v_external_reference := nullif(btrim(coalesce(p_payload->>'external_reference','')), '');
  v_idempotency_key := nullif(btrim(coalesce(p_payload->>'idempotency_key','')), '');
  v_lines := p_payload->'lines';
  v_metadata := coalesce(p_payload->'metadata','{}'::jsonb);

  IF v_type IS NULL OR v_type NOT IN (
    'opening_balance','payment_received','customer_advance','corona_deposit',
    'sale_recognition','provider_cogs','p2p_purchase','p2p_withdrawal',
    'operating_expense','capital_contribution','conversion','fee','refund',
    'fx_adjustment','adjustment'
  ) THEN
    RAISE EXCEPTION 'El tipo de asiento v2 no está permitido.';
  END IF;
  IF length(v_description) NOT BETWEEN 3 AND 240 THEN
    RAISE EXCEPTION 'Escribe una descripción de entre 3 y 240 caracteres.';
  END IF;
  IF v_occurred_at > now() + interval '5 minutes' THEN
    RAISE EXCEPTION 'La fecha del asiento no puede estar en el futuro.';
  END IF;
  IF v_external_source IS NOT NULL AND length(v_external_source) > 80 THEN
    RAISE EXCEPTION 'El origen externo es demasiado largo.';
  END IF;
  IF v_external_reference IS NOT NULL AND length(v_external_reference) > 120 THEN
    RAISE EXCEPTION 'La referencia externa es demasiado larga.';
  END IF;
  IF v_idempotency_key IS NULL OR length(v_idempotency_key) NOT BETWEEN 8 AND 120 THEN
    RAISE EXCEPTION 'Falta la clave idempotente del asiento.';
  END IF;
  IF jsonb_typeof(v_lines) <> 'array' THEN
    RAISE EXCEPTION 'El asiento no contiene líneas.';
  END IF;
  v_count := jsonb_array_length(v_lines);
  IF v_count NOT BETWEEN 2 AND 32 THEN
    RAISE EXCEPTION 'Cada asiento necesita entre dos y 32 líneas.';
  END IF;
  IF jsonb_typeof(v_metadata) <> 'object' THEN
    RAISE EXCEPTION 'Los metadatos del asiento deben ser un objeto.';
  END IF;

  v_hash := md5(p_payload::text);
  SELECT t.id, t.payload_hash, t.ledger_version
    INTO v_transaction_id, v_existing_hash, v_existing_version
  FROM public.owner_financial_transactions t
  WHERE t.idempotency_key = v_idempotency_key;

  IF FOUND THEN
    IF v_existing_version <> 2 OR v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'La clave de idempotencia ya se utilizó con otro movimiento.';
    END IF;
    RETURN v_transaction_id;
  END IF;

  IF (
    SELECT count(*) <> count(DISTINCT value->>'account_id')
    FROM jsonb_array_elements(v_lines)
  ) THEN
    RAISE EXCEPTION 'Cada cuenta solo puede aparecer una vez dentro del mismo asiento.';
  END IF;

  -- Lock accounts in a stable order, preventing deadlocks between concurrent postings.
  FOR v_line IN
    SELECT value
    FROM jsonb_array_elements(v_lines)
    ORDER BY value->>'account_id'
  LOOP
    IF jsonb_typeof(v_line) <> 'object'
       OR (v_line - ARRAY[
         'account_id','side','amount','fx_rate_to_usdt',
         'rate_source','rate_quality','rate_observed_at','memo'
       ]::text[]) <> '{}'::jsonb THEN
      RAISE EXCEPTION 'Una línea contiene campos no admitidos.';
    END IF;
    IF coalesce(v_line->>'account_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'Selecciona una cuenta válida para cada línea.';
    END IF;
    v_account_id := (v_line->>'account_id')::uuid;

    IF coalesce(v_line->>'side','') NOT IN ('debit','credit') THEN
      RAISE EXCEPTION 'La línea debe ser débito o crédito.';
    END IF;
    IF coalesce(v_line->>'amount','') !~ '^(0|[1-9][0-9]{0,15})(\.[0-9]{1,8})?$' THEN
      RAISE EXCEPTION 'El importe nativo debe ser positivo o cero, con hasta ocho decimales.';
    END IF;
    v_amount := (v_line->>'amount')::numeric(24,8);
    IF v_amount = 0 AND v_type <> 'opening_balance' THEN
      RAISE EXCEPTION 'Solo un asiento de apertura puede contener líneas en cero.';
    END IF;

    IF coalesce(v_line->>'fx_rate_to_usdt','') !~ '^(0|[1-9][0-9]{0,11})(\.[0-9]{1,12})?$' THEN
      RAISE EXCEPTION 'La tasa a USDT debe ser positiva y tener hasta 12 decimales.';
    END IF;
    v_rate := (v_line->>'fx_rate_to_usdt')::numeric(24,12);
    IF v_rate <= 0 THEN
      RAISE EXCEPTION 'La tasa a USDT debe ser mayor que cero.';
    END IF;
    v_rate_source := v_line->>'rate_source';
    v_rate_quality := v_line->>'rate_quality';
    IF coalesce(v_rate_source,'') NOT IN (
      'base_currency','contractual_parity','actual_transaction',
      'provider_api','owner_observed','market_quote','estimated'
    ) THEN
      RAISE EXCEPTION 'La fuente de la tasa no está permitida.';
    END IF;
    IF coalesce(v_rate_quality,'') NOT IN ('confirmed','partial','estimated') THEN
      RAISE EXCEPTION 'La calidad de la tasa no está permitida.';
    END IF;
    IF v_rate_source = 'estimated' AND v_rate_quality <> 'estimated' THEN
      RAISE EXCEPTION 'Una tasa estimada debe conservar calidad estimated.';
    END IF;
    IF coalesce(v_line->>'rate_observed_at','') = '' THEN
      RAISE EXCEPTION 'Cada línea debe conservar la fecha de observación de su tasa.';
    END IF;
    v_rate_observed_at := (v_line->>'rate_observed_at')::timestamptz;
    IF v_rate_observed_at IS NULL THEN
      RAISE EXCEPTION 'La fecha de observación de la tasa no puede ser nula.';
    END IF;
    IF v_rate_observed_at > v_occurred_at + interval '5 minutes' THEN
      RAISE EXCEPTION 'La tasa no puede haberse observado después del hecho contable.';
    END IF;
    IF coalesce(v_line->>'memo','') <> '' AND length(v_line->>'memo') > 240 THEN
      RAISE EXCEPTION 'La nota de la línea es demasiado larga.';
    END IF;

    SELECT a.* INTO v_account
    FROM public.owner_financial_accounts a
    WHERE a.id = v_account_id
    FOR UPDATE;
    IF NOT FOUND OR NOT v_account.is_active OR NOT v_account.is_posting_enabled
       OR v_account.account_class = 'unclassified' THEN
      RAISE EXCEPTION 'La cuenta no existe, está desactivada o no tiene clasificación contable.';
    END IF;
    IF v_account.asset_code = 'USDT'
       AND (v_rate <> 1 OR v_rate_source <> 'base_currency') THEN
      RAISE EXCEPTION 'USDT es la unidad funcional: su tasa debe ser 1 y la fuente base_currency.';
    END IF;
    IF v_account.asset_code = 'CORONA'
       AND (v_rate <> 1 OR v_rate_source <> 'contractual_parity') THEN
      RAISE EXCEPTION 'La Corona usa la paridad contractual 1:1 con USDT y debe indicarse explícitamente.';
    END IF;
    IF v_rate_source = 'base_currency' AND v_account.asset_code <> 'USDT' THEN
      RAISE EXCEPTION 'base_currency solo se admite para USDT.';
    END IF;
    IF v_rate_source = 'contractual_parity' AND v_account.asset_code <> 'CORONA' THEN
      RAISE EXCEPTION 'contractual_parity solo se admite para Coronas.';
    END IF;

    v_functional := round(v_amount * v_rate, 8);
    IF v_amount > 0 AND v_functional = 0 THEN
      RAISE EXCEPTION 'El equivalente funcional de una línea no puede redondearse a cero.';
    END IF;
    IF v_type = 'opening_balance' AND v_account.opening_balance_recorded_at IS NOT NULL THEN
      RAISE EXCEPTION 'Esta cuenta ya tiene un saldo inicial registrado.';
    END IF;

    IF v_line->>'side' = 'debit' THEN
      v_debits := v_debits + v_functional;
    ELSE
      v_credits := v_credits + v_functional;
    END IF;
  END LOOP;

  IF v_debits IS DISTINCT FROM v_credits THEN
    RAISE EXCEPTION 'El asiento no cuadra en USDT. Débitos %, créditos %.', v_debits, v_credits;
  END IF;

  INSERT INTO public.owner_financial_transactions (
    transaction_type, occurred_at, description, external_source,
    external_reference, idempotency_key, payload_hash, metadata,
    created_by, ledger_version, functional_currency
  ) VALUES (
    v_type, v_occurred_at, v_description, v_external_source,
    v_external_reference, v_idempotency_key, v_hash, v_metadata,
    v_uid, 2, 'USDT'
  )
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING id INTO v_transaction_id;

  IF v_transaction_id IS NULL THEN
    SELECT t.id, t.payload_hash, t.ledger_version
      INTO v_transaction_id, v_existing_hash, v_existing_version
    FROM public.owner_financial_transactions t
    WHERE t.idempotency_key = v_idempotency_key;
    IF v_existing_version <> 2 OR v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'La clave de idempotencia ya se utilizó con otro movimiento.';
    END IF;
    RETURN v_transaction_id;
  END IF;

  FOR v_line IN
    SELECT value
    FROM jsonb_array_elements(v_lines)
  LOOP
    v_account_id := (v_line->>'account_id')::uuid;
    SELECT a.asset_code INTO v_asset_code
    FROM public.owner_financial_accounts a
    WHERE a.id = v_account_id;

    INSERT INTO public.owner_financial_journal_entries (
      transaction_id, account_id, asset_code, side, native_amount,
      fx_rate_to_usdt, rate_source, rate_quality, rate_observed_at, memo
    ) VALUES (
      v_transaction_id, v_account_id, v_asset_code,
      v_line->>'side', (v_line->>'amount')::numeric(24,8),
      (v_line->>'fx_rate_to_usdt')::numeric(24,12),
      v_line->>'rate_source', v_line->>'rate_quality',
      (v_line->>'rate_observed_at')::timestamptz,
      nullif(btrim(coalesce(v_line->>'memo','')), '')
    );
  END LOOP;

  IF v_type = 'opening_balance' THEN
    UPDATE public.owner_financial_accounts a
    SET opening_balance_recorded_at = coalesce(a.opening_balance_recorded_at, v_occurred_at)
    WHERE a.id IN (
      SELECT (value->>'account_id')::uuid
      FROM jsonb_array_elements(v_lines)
    );
  END IF;

  RETURN v_transaction_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.owner_financial_post_journal_v2(p_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RETURN private.owner_financial_post_journal_v2(p_payload);
END;
$function$;

-- 7) Reversals are new balanced journal headers and never mutate the original.
CREATE OR REPLACE FUNCTION private.owner_financial_reverse_journal_v2(
  p_transaction_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_original public.owner_financial_transactions%rowtype;
  v_existing uuid;
  v_reversal uuid;
  v_reason text := btrim(coalesce(p_reason,''));
BEGIN
  IF v_uid IS NULL OR NOT private.is_admin() THEN
    RAISE EXCEPTION 'Solo el administrador puede revertir un asiento v2.'
      USING ERRCODE = '42501';
  END IF;
  IF p_transaction_id IS NULL OR length(v_reason) NOT BETWEEN 5 AND 240 THEN
    RAISE EXCEPTION 'Indica el motivo de la reversión (5 a 240 caracteres).';
  END IF;

  SELECT t.* INTO v_original
  FROM public.owner_financial_transactions t
  WHERE t.id = p_transaction_id AND t.ledger_version = 2
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se encontró el asiento v2 que deseas revertir.';
  END IF;
  IF v_original.transaction_type = 'reversal' THEN
    RAISE EXCEPTION 'No puedes revertir otra reversión.';
  END IF;

  SELECT t.id INTO v_existing
  FROM public.owner_financial_transactions t
  WHERE t.reversal_of = p_transaction_id;
  IF FOUND THEN
    RETURN v_existing;
  END IF;

  INSERT INTO public.owner_financial_transactions (
    transaction_type, occurred_at, description, external_source,
    external_reference, idempotency_key, payload_hash, reversal_of,
    metadata, created_by, ledger_version, functional_currency
  ) VALUES (
    'reversal', now(), 'Reversión v2: ' || v_reason,
    'owner_financial_journal_v2', p_transaction_id::text,
    'reverse-journal:' || p_transaction_id::text,
    md5(p_transaction_id::text || ':' || v_reason),
    p_transaction_id, jsonb_build_object('reason',v_reason), v_uid, 2, 'USDT'
  )
  ON CONFLICT (reversal_of) DO NOTHING
  RETURNING id INTO v_reversal;

  IF v_reversal IS NULL THEN
    SELECT t.id INTO v_existing
    FROM public.owner_financial_transactions t
    WHERE t.reversal_of = p_transaction_id;
    RETURN v_existing;
  END IF;

  INSERT INTO public.owner_financial_journal_entries (
    transaction_id, account_id, asset_code, side, native_amount,
    fx_rate_to_usdt, rate_source, rate_quality, rate_observed_at, memo
  )
  SELECT
    v_reversal, j.account_id, j.asset_code,
    CASE WHEN j.side = 'debit' THEN 'credit' ELSE 'debit' END,
    j.native_amount, j.fx_rate_to_usdt, j.rate_source, j.rate_quality,
    j.rate_observed_at,
    'Reversión: ' || coalesce(j.memo,v_original.description)
  FROM public.owner_financial_journal_entries j
  WHERE j.transaction_id = p_transaction_id
  ORDER BY j.id;

  RETURN v_reversal;
END;
$function$;

CREATE OR REPLACE FUNCTION public.owner_financial_reverse_journal_v2(
  p_transaction_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RETURN private.owner_financial_reverse_journal_v2(p_transaction_id,p_reason);
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_post_journal_v2(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.owner_financial_reverse_journal_v2(uuid,text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.owner_financial_post_journal_v2(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.owner_financial_reverse_journal_v2(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.owner_financial_post_journal_v2(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION private.owner_financial_reverse_journal_v2(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.owner_financial_post_journal_v2(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.owner_financial_reverse_journal_v2(uuid,text) TO authenticated;

-- 8) Native balances combine legacy v1 flows and v2 journal lines.
-- Functional balances come only from v2 lines; unvalued v1 history is flagged.
CREATE OR REPLACE VIEW public.owner_financial_account_balances_v2
WITH (security_invoker = true)
AS
SELECT
  a.id AS account_id,
  a.code,
  a.name,
  a.asset_code,
  a.account_kind,
  a.account_class,
  a.normal_side,
  a.is_active,
  a.is_system,
  a.is_posting_enabled,
  a.opening_balance_recorded_at,
  coalesce(legacy.native_balance,0::numeric) AS v1_native_balance,
  coalesce(journal.native_balance,0::numeric) AS v2_native_balance,
  coalesce(legacy.native_balance,0::numeric) + coalesce(journal.native_balance,0::numeric)
    AS calculated_native_balance,
  coalesce(journal.functional_balance_usdt,0::numeric) AS calculated_functional_balance_usdt,
  coalesce(legacy.has_unvalued_nonzero, false) AS has_unvalued_v1_history,
  coalesce(journal.all_rates_confirmed, true) AS all_v2_rates_confirmed,
  CASE
    WHEN a.account_class IN ('asset','liability','equity','clearing')
      THEN a.opening_balance_recorded_at IS NOT NULL
       AND NOT coalesce(legacy.has_unvalued_nonzero, false)
       AND coalesce(journal.all_rates_confirmed, true)
    ELSE NULL
  END AS functional_balance_complete,
  CASE
    WHEN coalesce(legacy.has_unvalued_nonzero, false) THEN 'incomplete_v1_unvalued_history'
    WHEN a.account_class IN ('asset','liability','equity','clearing')
         AND a.opening_balance_recorded_at IS NULL THEN 'incomplete_missing_opening_balance'
    WHEN NOT coalesce(journal.all_rates_confirmed, true) THEN 'partial_or_estimated_rate'
    ELSE 'confirmed_v2_history_only'
  END AS functional_balance_status,
  snapshot.observed_amount AS latest_observed_balance,
  snapshot.source AS latest_snapshot_source,
  snapshot.confidence AS latest_snapshot_confidence,
  snapshot.source_reference AS latest_snapshot_reference,
  snapshot.captured_at AS latest_snapshot_at
FROM public.owner_financial_accounts a
LEFT JOIN LATERAL (
  SELECT
    sum(CASE WHEN e.direction='in' THEN e.amount ELSE -e.amount END) AS native_balance,
    bool_or(e.amount <> 0) AS has_unvalued_nonzero
  FROM public.owner_financial_entries e
  WHERE e.account_id = a.id
) legacy ON true
LEFT JOIN LATERAL (
  SELECT
    sum(CASE
      WHEN (a.normal_side='debit' AND j.side='debit')
        OR (a.normal_side='credit' AND j.side='credit')
      THEN j.native_amount ELSE -j.native_amount END) AS native_balance,
    sum(CASE
      WHEN (a.normal_side='debit' AND j.side='debit')
        OR (a.normal_side='credit' AND j.side='credit')
      THEN j.functional_amount_usdt ELSE -j.functional_amount_usdt END) AS functional_balance_usdt,
    bool_and(j.rate_quality='confirmed') AS all_rates_confirmed
  FROM public.owner_financial_journal_entries j
  WHERE j.account_id = a.id
) journal ON true
LEFT JOIN LATERAL (
  SELECT s.observed_amount,s.source,s.confidence,s.source_reference,s.captured_at
  FROM public.owner_financial_balance_snapshots s
  WHERE s.account_id=a.id
  ORDER BY s.captured_at DESC,s.created_at DESC
  LIMIT 1
) snapshot ON true;

REVOKE ALL ON TABLE public.owner_financial_account_balances_v2 FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.owner_financial_account_balances_v2 TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_account_balances_v2 TO service_role;

COMMENT ON TABLE public.owner_financial_journal_entries IS
  'Líneas append-only del diario v2, con importe nativo y valoración histórica funcional en USDT.';
COMMENT ON VIEW public.owner_financial_account_balances_v2 IS
  'Saldos nativos v1+v2 y valoración funcional USDT v2; marca incompleta cualquier historia legacy sin tasa o saldo de apertura.';

COMMIT;
