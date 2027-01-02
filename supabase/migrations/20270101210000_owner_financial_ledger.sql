-- Libro financiero propio de Tienda El Castillo.
-- Aditivo, aislado de la cartera de Coronas de clientes y del checkout.
-- No modifica precios, pedidos, métodos de pago ni movimientos existentes.

CREATE TABLE IF NOT EXISTS public.owner_financial_accounts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  code text NOT NULL UNIQUE CHECK (code ~ '^[a-z0-9][a-z0-9_-]{1,63}$'),
  name text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 100),
  asset_code text NOT NULL CHECK (asset_code IN ('CUP','MOBILE','QUSD','USDT','CORONA')),
  account_kind text NOT NULL CHECK (account_kind IN (
    'cash','mobile_credit','payment_wallet','prepaid_balance',
    'customer_liability','expense','income','other'
  )),
  CHECK (asset_code <> 'MOBILE' OR account_kind = 'mobile_credit'),
  CHECK (asset_code <> 'CORONA' OR account_kind = 'customer_liability'),
  CHECK (account_kind <> 'customer_liability' OR asset_code = 'CORONA'),
  CHECK (account_kind <> 'prepaid_balance' OR asset_code = 'USDT'),
  is_active boolean NOT NULL DEFAULT true,
  is_system boolean NOT NULL DEFAULT false,
  opening_balance_recorded_at timestamptz,
  display_order integer NOT NULL DEFAULT 100,
  notes text CHECK (notes IS NULL OR length(notes) <= 500),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  updated_by uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.owner_financial_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_type text NOT NULL CHECK (transaction_type IN (
    'opening_balance','income','expense','transfer','conversion','fee',
    'provider_topup','mobile_resale','customer_liability','refund',
    'adjustment','reversal'
  )),
  occurred_at timestamptz NOT NULL DEFAULT now(),
  description text NOT NULL CHECK (length(btrim(description)) BETWEEN 3 AND 240),
  external_source text CHECK (external_source IS NULL OR length(btrim(external_source)) BETWEEN 1 AND 80),
  external_reference text CHECK (external_reference IS NULL OR length(btrim(external_reference)) BETWEEN 1 AND 120),
  idempotency_key text UNIQUE CHECK (idempotency_key IS NULL OR length(idempotency_key) BETWEEN 8 AND 120),
  payload_hash text,
  reversal_of uuid UNIQUE REFERENCES public.owner_financial_transactions(id) ON DELETE RESTRICT,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(metadata) = 'object'),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK ((transaction_type = 'reversal') = (reversal_of IS NOT NULL))
);

CREATE TABLE IF NOT EXISTS public.owner_financial_entries (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id uuid NOT NULL REFERENCES public.owner_financial_transactions(id) ON DELETE RESTRICT,
  account_id uuid NOT NULL REFERENCES public.owner_financial_accounts(id) ON DELETE RESTRICT,
  direction text NOT NULL CHECK (direction IN ('in','out')),
  amount numeric(24,8) NOT NULL CHECK (amount >= 0),
  asset_code text NOT NULL CHECK (asset_code IN ('CUP','MOBILE','QUSD','USDT','CORONA')),
  note text CHECK (note IS NULL OR length(note) <= 240),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.owner_financial_balance_snapshots (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  account_id uuid NOT NULL REFERENCES public.owner_financial_accounts(id) ON DELETE RESTRICT,
  observed_amount numeric(24,8) NOT NULL CHECK (observed_amount >= 0),
  source text NOT NULL CHECK (source IN (
    'owner_manual','provider_api','bank_reader','phone_reader','external_statement'
  )),
  confidence text NOT NULL CHECK (confidence IN ('confirmed','partial','estimated','manual')),
  source_reference text CHECK (source_reference IS NULL OR length(source_reference) <= 120),
  notes text CHECK (notes IS NULL OR length(notes) <= 500),
  captured_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS owner_financial_entries_account_created_idx
  ON public.owner_financial_entries(account_id, created_at DESC);
CREATE INDEX IF NOT EXISTS owner_financial_entries_transaction_idx
  ON public.owner_financial_entries(transaction_id);
CREATE INDEX IF NOT EXISTS owner_financial_transactions_occurred_idx
  ON public.owner_financial_transactions(occurred_at DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS owner_financial_snapshots_account_captured_idx
  ON public.owner_financial_balance_snapshots(account_id, captured_at DESC);

ALTER TABLE public.owner_financial_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.owner_financial_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.owner_financial_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.owner_financial_balance_snapshots ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS owner_financial_accounts_admin_select ON public.owner_financial_accounts;
CREATE POLICY owner_financial_accounts_admin_select
  ON public.owner_financial_accounts FOR SELECT TO authenticated
  USING ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_accounts_admin_insert ON public.owner_financial_accounts;
CREATE POLICY owner_financial_accounts_admin_insert
  ON public.owner_financial_accounts FOR INSERT TO authenticated
  WITH CHECK ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_accounts_admin_update ON public.owner_financial_accounts;
CREATE POLICY owner_financial_accounts_admin_update
  ON public.owner_financial_accounts FOR UPDATE TO authenticated
  USING ((SELECT private.is_admin()))
  WITH CHECK ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_transactions_admin_select ON public.owner_financial_transactions;
CREATE POLICY owner_financial_transactions_admin_select
  ON public.owner_financial_transactions FOR SELECT TO authenticated
  USING ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_entries_admin_select ON public.owner_financial_entries;
CREATE POLICY owner_financial_entries_admin_select
  ON public.owner_financial_entries FOR SELECT TO authenticated
  USING ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_snapshots_admin_select ON public.owner_financial_balance_snapshots;
CREATE POLICY owner_financial_snapshots_admin_select
  ON public.owner_financial_balance_snapshots FOR SELECT TO authenticated
  USING ((SELECT private.is_admin()));

DROP POLICY IF EXISTS owner_financial_snapshots_admin_insert ON public.owner_financial_balance_snapshots;
CREATE POLICY owner_financial_snapshots_admin_insert
  ON public.owner_financial_balance_snapshots FOR INSERT TO authenticated
  WITH CHECK ((SELECT private.is_admin()));

-- RLS does not replace SQL grants. Remove broad default table privileges first.
REVOKE ALL ON TABLE public.owner_financial_accounts FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.owner_financial_transactions FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.owner_financial_entries FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.owner_financial_balance_snapshots FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE public.owner_financial_accounts TO authenticated;
GRANT INSERT (code,name,asset_code,account_kind,display_order,notes) ON TABLE public.owner_financial_accounts TO authenticated;
GRANT UPDATE (name,is_active,display_order,notes) ON TABLE public.owner_financial_accounts TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_transactions TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_entries TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_balance_snapshots TO authenticated;
GRANT INSERT (account_id,observed_amount,source,confidence,source_reference,notes,captured_at) ON TABLE public.owner_financial_balance_snapshots TO authenticated;
GRANT ALL ON TABLE public.owner_financial_accounts TO service_role;
GRANT ALL ON TABLE public.owner_financial_transactions TO service_role;
GRANT ALL ON TABLE public.owner_financial_entries TO service_role;
GRANT ALL ON TABLE public.owner_financial_balance_snapshots TO service_role;

CREATE OR REPLACE FUNCTION private.owner_financial_reject_mutation()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $function$
BEGIN
  RAISE EXCEPTION 'Los registros financieros contabilizados no se editan ni eliminan. Registra una reversión.';
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_reject_mutation() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS owner_financial_transactions_append_only ON public.owner_financial_transactions;
CREATE TRIGGER owner_financial_transactions_append_only
  BEFORE UPDATE OR DELETE ON public.owner_financial_transactions
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_reject_mutation();

DROP TRIGGER IF EXISTS owner_financial_entries_append_only ON public.owner_financial_entries;
CREATE TRIGGER owner_financial_entries_append_only
  BEFORE UPDATE OR DELETE ON public.owner_financial_entries
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_reject_mutation();

DROP TRIGGER IF EXISTS owner_financial_snapshots_append_only ON public.owner_financial_balance_snapshots;
CREATE TRIGGER owner_financial_snapshots_append_only
  BEFORE UPDATE OR DELETE ON public.owner_financial_balance_snapshots
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_reject_mutation();

CREATE OR REPLACE FUNCTION private.owner_financial_accounts_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  NEW.updated_at := now();
  NEW.updated_by := auth.uid();

  IF TG_OP = 'UPDATE' AND NEW.asset_code IS DISTINCT FROM OLD.asset_code THEN
    IF EXISTS (
      SELECT 1 FROM public.owner_financial_entries e WHERE e.account_id = OLD.id
    ) THEN
      RAISE EXCEPTION 'No puedes cambiar la unidad de una cuenta que ya tiene movimientos.';
    END IF;
  END IF;

  IF TG_OP = 'UPDATE' AND NEW.account_kind IS DISTINCT FROM OLD.account_kind THEN
    IF EXISTS (
      SELECT 1 FROM public.owner_financial_entries e WHERE e.account_id = OLD.id
    ) THEN
      RAISE EXCEPTION 'No puedes cambiar el tipo de una cuenta que ya tiene movimientos.';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_accounts_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS owner_financial_accounts_guard ON public.owner_financial_accounts;
CREATE TRIGGER owner_financial_accounts_guard
  BEFORE UPDATE ON public.owner_financial_accounts
  FOR EACH ROW EXECUTE FUNCTION private.owner_financial_accounts_guard();

CREATE OR REPLACE FUNCTION private.owner_financial_post_transaction(p_payload jsonb)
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
  v_entries jsonb;
  v_entry jsonb;
  v_count integer;
  v_index integer;
  v_account_id uuid;
  v_account public.owner_financial_accounts%rowtype;
  v_transaction_id uuid;
  v_existing_hash text;
  v_source_asset text;
  v_destination_asset text;
  v_source_kind text;
  v_destination_kind text;
  v_first_direction text;
  v_second_direction text;
  v_amount numeric(24,8);
  v_first_amount numeric(24,8);
  v_second_amount numeric(24,8);
BEGIN
  IF v_uid IS NULL OR NOT private.is_admin() THEN
    RAISE EXCEPTION 'Solo el administrador puede usar el libro financiero.'
      USING ERRCODE = '42501';
  END IF;

  IF p_payload IS NULL OR jsonb_typeof(p_payload) <> 'object' THEN
    RAISE EXCEPTION 'El movimiento enviado no es válido.';
  END IF;
  IF p_payload - ARRAY[
    'transaction_type','description','occurred_at','external_source',
    'external_reference','idempotency_key','entries','metadata'
  ]::text[] <> '{}'::jsonb THEN
    RAISE EXCEPTION 'El movimiento contiene campos no admitidos.';
  END IF;

  v_type := p_payload->>'transaction_type';
  v_description := btrim(coalesce(p_payload->>'description',''));
  v_occurred_at := coalesce(nullif(p_payload->>'occurred_at','')::timestamptz, now());
  v_external_source := nullif(btrim(coalesce(p_payload->>'external_source','')), '');
  v_external_reference := nullif(btrim(coalesce(p_payload->>'external_reference','')), '');
  v_idempotency_key := nullif(btrim(coalesce(p_payload->>'idempotency_key','')), '');
  v_entries := p_payload->'entries';

  IF v_type IS NULL OR v_type NOT IN (
    'opening_balance','income','expense','transfer','conversion','fee',
    'provider_topup','mobile_resale','customer_liability','refund','adjustment'
  ) THEN
    RAISE EXCEPTION 'El tipo de movimiento no está permitido.';
  END IF;
  IF length(v_description) NOT BETWEEN 3 AND 240 THEN
    RAISE EXCEPTION 'Escribe una descripción de entre 3 y 240 caracteres.';
  END IF;
  IF v_occurred_at > now() + interval '5 minutes' THEN
    RAISE EXCEPTION 'La fecha del movimiento no puede estar en el futuro.';
  END IF;
  IF v_external_source IS NOT NULL AND length(v_external_source) > 80 THEN
    RAISE EXCEPTION 'El origen externo es demasiado largo.';
  END IF;
  IF v_external_reference IS NOT NULL AND length(v_external_reference) > 120 THEN
    RAISE EXCEPTION 'La referencia externa es demasiado larga.';
  END IF;
  IF v_idempotency_key IS NULL OR length(v_idempotency_key) NOT BETWEEN 8 AND 120 THEN
    RAISE EXCEPTION 'Falta la clave de idempotencia del movimiento.';
  END IF;
  IF jsonb_typeof(v_entries) <> 'array' THEN
    RAISE EXCEPTION 'El movimiento no contiene sus partidas.';
  END IF;
  v_count := jsonb_array_length(v_entries);
  IF v_count NOT BETWEEN 1 AND 2 THEN
    RAISE EXCEPTION 'Cada movimiento debe contener una o dos partidas.';
  END IF;
  IF jsonb_typeof(coalesce(p_payload->'metadata','{}'::jsonb)) <> 'object' THEN
    RAISE EXCEPTION 'Los datos auxiliares deben ser un objeto.';
  END IF;

  v_hash := md5(p_payload::text);
  SELECT t.id, t.payload_hash
    INTO v_transaction_id, v_existing_hash
  FROM public.owner_financial_transactions t
  WHERE t.idempotency_key = v_idempotency_key;

  IF FOUND THEN
    IF v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'La clave de idempotencia ya se utilizó con otro movimiento.';
    END IF;
    RETURN v_transaction_id;
  END IF;

  FOR v_index IN 0..v_count-1 LOOP
    v_entry := v_entries->v_index;
    IF jsonb_typeof(v_entry) <> 'object'
       OR (v_entry - ARRAY['account_id','direction','amount','note']::text[]) <> '{}'::jsonb THEN
      RAISE EXCEPTION 'Una partida contiene campos no admitidos.';
    END IF;
    IF coalesce(v_entry->>'account_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN
      RAISE EXCEPTION 'Selecciona una cuenta válida.';
    END IF;
    v_account_id := (v_entry->>'account_id')::uuid;
    IF v_entry->>'direction' NOT IN ('in','out') THEN
      RAISE EXCEPTION 'La dirección del movimiento no es válida.';
    END IF;
    IF coalesce(v_entry->>'amount','') !~ '^(0|[1-9][0-9]{0,15})(\.[0-9]{1,8})?$' THEN
      RAISE EXCEPTION 'El importe debe ser positivo o cero, con hasta ocho decimales y sin separadores de miles.';
    END IF;
    v_amount := (v_entry->>'amount')::numeric(24,8);
    IF v_amount = 0 AND v_type <> 'opening_balance' THEN
      RAISE EXCEPTION 'Solo el saldo inicial puede registrarse con importe cero.';
    END IF;
    IF v_amount < 0 THEN
      RAISE EXCEPTION 'El importe no puede ser negativo.';
    END IF;
    IF coalesce(v_entry->>'note','') <> '' AND length(v_entry->>'note') > 240 THEN
      RAISE EXCEPTION 'La nota de la partida es demasiado larga.';
    END IF;

    SELECT a.* INTO v_account
    FROM public.owner_financial_accounts a
    WHERE a.id = v_account_id AND a.is_active = true
    FOR UPDATE;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'La cuenta seleccionada no existe o está desactivada.';
    END IF;

    IF v_type = 'opening_balance' AND v_account.opening_balance_recorded_at IS NOT NULL THEN
      RAISE EXCEPTION 'Esta cuenta ya tiene un saldo inicial registrado. Corrige mediante una reversión o ajuste documentado.';
    END IF;

    IF v_index = 0 THEN
      v_source_asset := v_account.asset_code;
      v_source_kind := v_account.account_kind;
      v_first_direction := v_entry->>'direction';
      v_first_amount := v_amount;
    ELSE
      v_destination_asset := v_account.asset_code;
      v_destination_kind := v_account.account_kind;
      v_second_direction := v_entry->>'direction';
      v_second_amount := v_amount;
    END IF;
  END LOOP;

  IF v_count = 2 AND (v_entries->0->>'account_id')::uuid = (v_entries->1->>'account_id')::uuid THEN
    RAISE EXCEPTION 'Un movimiento de dos partidas necesita dos cuentas diferentes.';
  END IF;

  IF v_count = 1 THEN
    IF v_type IN ('income','opening_balance') AND v_first_direction <> 'in' THEN
      RAISE EXCEPTION 'Este tipo de movimiento debe aumentar una cuenta.';
    ELSIF v_type IN ('expense','fee') AND v_first_direction <> 'out' THEN
      RAISE EXCEPTION 'Este tipo de movimiento debe reducir una cuenta.';
    ELSIF v_type NOT IN ('income','opening_balance','expense','fee','adjustment') THEN
      RAISE EXCEPTION 'Este tipo de movimiento necesita dos cuentas.';
    END IF;
  ELSE
    IF v_type IN ('transfer','provider_topup') THEN
      IF v_first_direction <> 'out' OR v_second_direction <> 'in'
         OR v_source_asset IS DISTINCT FROM v_destination_asset
         OR v_first_amount IS DISTINCT FROM v_second_amount THEN
        RAISE EXCEPTION 'Una transferencia interna debe mover el mismo importe y unidad entre dos cuentas.';
      END IF;
    ELSIF v_type IN ('conversion','mobile_resale') THEN
      IF v_first_direction <> 'out' OR v_second_direction <> 'in'
         OR v_source_asset IS NOT DISTINCT FROM v_destination_asset THEN
        RAISE EXCEPTION 'Una conversión debe reducir una unidad y aumentar otra.';
      END IF;
      IF v_type = 'mobile_resale'
         AND (v_source_asset <> 'MOBILE' OR v_destination_asset <> 'CUP') THEN
        RAISE EXCEPTION 'Una venta de saldo móvil debe convertir Cubacel en CUP.';
      END IF;
    ELSIF v_type = 'customer_liability' THEN
      IF v_first_direction <> 'in' OR v_second_direction <> 'in'
         OR v_source_kind = 'customer_liability' OR v_destination_kind <> 'customer_liability' THEN
        RAISE EXCEPTION 'La obligación de Coronas debe registrarse como entrada en la cuenta de obligación y en la cuenta que recibió el dinero.';
      END IF;
    ELSIF v_type = 'refund' THEN
      IF v_first_direction <> 'out' OR v_second_direction <> 'out'
         OR v_source_kind <> 'customer_liability' OR v_destination_kind = 'customer_liability' THEN
        RAISE EXCEPTION 'La devolución debe reducir la obligación y la cuenta de la que sale el reembolso.';
      END IF;
    ELSE
      RAISE EXCEPTION 'Este tipo de movimiento solo admite una partida.';
    END IF;
  END IF;

  INSERT INTO public.owner_financial_transactions (
    transaction_type, occurred_at, description, external_source,
    external_reference, idempotency_key, payload_hash, metadata, created_by
  ) VALUES (
    v_type, v_occurred_at, v_description, v_external_source,
    v_external_reference, v_idempotency_key, v_hash,
    coalesce(p_payload->'metadata','{}'::jsonb), v_uid
  )
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING id INTO v_transaction_id;

  IF v_transaction_id IS NULL THEN
    SELECT t.id, t.payload_hash INTO v_transaction_id, v_existing_hash
    FROM public.owner_financial_transactions t
    WHERE t.idempotency_key = v_idempotency_key;
    IF v_existing_hash IS DISTINCT FROM v_hash THEN
      RAISE EXCEPTION 'La clave de idempotencia ya se utilizó con otro movimiento.';
    END IF;
    RETURN v_transaction_id;
  END IF;

  FOR v_index IN 0..v_count-1 LOOP
    v_entry := v_entries->v_index;
    v_account_id := (v_entry->>'account_id')::uuid;
    SELECT a.asset_code INTO v_source_asset
    FROM public.owner_financial_accounts a WHERE a.id = v_account_id;
    INSERT INTO public.owner_financial_entries (
      transaction_id, account_id, direction, amount, asset_code, note
    ) VALUES (
      v_transaction_id, v_account_id, v_entry->>'direction',
      (v_entry->>'amount')::numeric(24,8), v_source_asset,
      nullif(btrim(coalesce(v_entry->>'note','')), '')
    );
  END LOOP;

  IF v_type = 'opening_balance' THEN
    UPDATE public.owner_financial_accounts a
    SET opening_balance_recorded_at = coalesce(a.opening_balance_recorded_at, v_occurred_at)
    WHERE a.id = (v_entries->0->>'account_id')::uuid;
  END IF;

  RETURN v_transaction_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.owner_financial_post_transaction(p_payload jsonb)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RETURN private.owner_financial_post_transaction(p_payload);
END;
$function$;

CREATE OR REPLACE FUNCTION private.owner_financial_reverse_transaction(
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
  v_entry record;
  v_reason text := btrim(coalesce(p_reason,''));
BEGIN
  IF v_uid IS NULL OR NOT private.is_admin() THEN
    RAISE EXCEPTION 'Solo el administrador puede revertir movimientos.'
      USING ERRCODE = '42501';
  END IF;
  IF p_transaction_id IS NULL OR length(v_reason) NOT BETWEEN 5 AND 240 THEN
    RAISE EXCEPTION 'Indica el motivo de la reversión (5 a 240 caracteres).';
  END IF;

  SELECT t.* INTO v_original
  FROM public.owner_financial_transactions t
  WHERE t.id = p_transaction_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se encontró el movimiento que deseas revertir.';
  END IF;
  IF v_original.transaction_type = 'reversal' THEN
    RAISE EXCEPTION 'No puedes revertir una reversión.';
  END IF;

  SELECT t.id INTO v_existing
  FROM public.owner_financial_transactions t
  WHERE t.reversal_of = p_transaction_id;
  IF FOUND THEN
    RETURN v_existing;
  END IF;

  INSERT INTO public.owner_financial_transactions (
    transaction_type, occurred_at, description, external_source,
    external_reference, idempotency_key, payload_hash, reversal_of, metadata, created_by
  ) VALUES (
    'reversal', now(), 'Reversión: ' || v_reason,
    'owner_financial_ledger', p_transaction_id::text,
    'reverse:' || p_transaction_id::text, md5(p_transaction_id::text || ':' || v_reason),
    p_transaction_id, jsonb_build_object('reason',v_reason), v_uid
  )
  RETURNING id INTO v_reversal;

  FOR v_entry IN
    SELECT e.account_id, e.direction, e.amount, e.asset_code, e.note
    FROM public.owner_financial_entries e
    WHERE e.transaction_id = p_transaction_id
    ORDER BY e.created_at, e.id
  LOOP
    INSERT INTO public.owner_financial_entries (
      transaction_id, account_id, direction, amount, asset_code, note
    ) VALUES (
      v_reversal, v_entry.account_id,
      CASE WHEN v_entry.direction = 'in' THEN 'out' ELSE 'in' END,
      v_entry.amount, v_entry.asset_code, 'Reversión de ' || coalesce(v_entry.note,v_original.description)
    );
  END LOOP;

  RETURN v_reversal;
EXCEPTION
  WHEN unique_violation THEN
    SELECT t.id INTO v_existing
    FROM public.owner_financial_transactions t
    WHERE t.reversal_of = p_transaction_id;
    IF v_existing IS NOT NULL THEN
      RETURN v_existing;
    END IF;
    RAISE;
END;
$function$;

CREATE OR REPLACE FUNCTION public.owner_financial_reverse_transaction(
  p_transaction_id uuid,
  p_reason text
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  RETURN private.owner_financial_reverse_transaction(p_transaction_id,p_reason);
END;
$function$;

REVOKE ALL ON FUNCTION private.owner_financial_post_transaction(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.owner_financial_reverse_transaction(uuid,text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.owner_financial_post_transaction(jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.owner_financial_reverse_transaction(uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.owner_financial_post_transaction(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION private.owner_financial_reverse_transaction(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.owner_financial_post_transaction(jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.owner_financial_reverse_transaction(uuid,text) TO authenticated;

CREATE OR REPLACE VIEW public.owner_financial_account_balances
WITH (security_invoker = true)
AS
SELECT
  a.id AS account_id,
  a.code,
  a.name,
  a.asset_code,
  a.account_kind,
  a.is_active,
  a.is_system,
  a.opening_balance_recorded_at,
  a.display_order,
  coalesce(b.calculated_balance,0::numeric) AS calculated_balance,
  s.observed_amount AS latest_observed_balance,
  s.source AS latest_snapshot_source,
  s.confidence AS latest_snapshot_confidence,
  s.source_reference AS latest_snapshot_reference,
  s.captured_at AS latest_snapshot_at,
  CASE
    WHEN a.opening_balance_recorded_at IS NULL OR s.id IS NULL THEN NULL
    ELSE s.observed_amount - coalesce(b.calculated_balance,0::numeric)
  END AS reconciliation_difference
FROM public.owner_financial_accounts a
LEFT JOIN LATERAL (
  SELECT sum(CASE WHEN e.direction='in' THEN e.amount ELSE -e.amount END) AS calculated_balance
  FROM public.owner_financial_entries e
  WHERE e.account_id=a.id
) b ON true
LEFT JOIN LATERAL (
  SELECT snap.id,snap.observed_amount,snap.source,snap.confidence,snap.source_reference,snap.captured_at
  FROM public.owner_financial_balance_snapshots snap
  WHERE snap.account_id=a.id
  ORDER BY snap.captured_at DESC,snap.created_at DESC
  LIMIT 1
) s ON true;

REVOKE ALL ON TABLE public.owner_financial_account_balances FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.owner_financial_account_balances TO authenticated;
GRANT SELECT ON TABLE public.owner_financial_account_balances TO service_role;

INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,is_active,is_system,display_order,notes)
VALUES
  ('cup_bank','CUP bancario','CUP','cash',true,true,10,'Cuenta agregada para bancos y tarjetas CUP. Crea cuentas separadas si necesitas distinguir bancos.'),
  ('cubacel_mobile','Saldo móvil Cubacel','MOBILE','mobile_credit',true,true,20,'Crédito móvil disponible; no es un saldo bancario.'),
  ('qvapay_qusd','QUSD en QvaPay','QUSD','payment_wallet',true,true,30,'Saldo QUSD de QvaPay antes de su retiro a USDT.'),
  ('external_usdt_wallet','USDT en wallet externa','USDT','payment_wallet',true,true,40,'USDT realmente recibido en la wallet externa.'),
  ('central_one_prepaid','Saldo prepago Central One','USDT','prepaid_balance',true,true,50,'Saldo prepago del proveedor; no es el historial de su catálogo.'),
  ('customer_coronas_liability','Coronas pendientes de clientes','CORONA','customer_liability',true,true,60,'Obligación de la tienda frente a los saldos de Coronas de clientes.')
ON CONFLICT (code) DO NOTHING;

COMMENT ON TABLE public.owner_financial_accounts IS
  'Cuentas internas multiactivo del propietario. No sustituye la cartera de Coronas de clientes.';
COMMENT ON TABLE public.owner_financial_transactions IS
  'Cabeceras append-only de movimientos del libro financiero del propietario.';
COMMENT ON TABLE public.owner_financial_entries IS
  'Partidas append-only en unidades de activo explícitas; importes exactos NUMERIC.';
COMMENT ON TABLE public.owner_financial_balance_snapshots IS
  'Saldos observados fechados; nunca sustituyen el mayor calculado.';
COMMENT ON VIEW public.owner_financial_account_balances IS
  'Vista de saldos calculados y última observación; security_invoker aplica RLS de las tablas base.';
