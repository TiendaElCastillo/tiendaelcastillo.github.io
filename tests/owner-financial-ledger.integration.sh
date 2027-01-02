#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="owner_financial_ledger_test"
MIGRATION="supabase/migrations/20270101210000_owner_financial_ledger.sql"
INDEX_MIGRATION="supabase/migrations/20270102022500_owner_financial_fk_indexes.sql"
test -f "$MIGRATION"
test -f "$INDEX_MIGRATION"

export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
cleanup() {
  export PGDATABASE=postgres
  dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT
export PGDATABASE="$TEST_DATABASE"

echo "==> Crear una base Supabase mínima e identidades sintéticas"
psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA auth;
CREATE SCHEMA private;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE TABLE auth.users(id uuid PRIMARY KEY);
CREATE TABLE public.profiles(id uuid PRIMARY KEY REFERENCES auth.users(id), role text NOT NULL);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$function$;

CREATE OR REPLACE FUNCTION private.is_admin()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id=auth.uid() AND p.role='admin'
  )
$function$;

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.is_admin() TO authenticated;

INSERT INTO auth.users(id) VALUES
  ('11111111-1111-4111-8111-111111111111'),
  ('22222222-2222-4222-8222-222222222222');
INSERT INTO public.profiles(id,role) VALUES
  ('11111111-1111-4111-8111-111111111111','admin'),
  ('22222222-2222-4222-8222-222222222222','customer');
SQL

echo "==> Aplicar las migraciones reales del libro financiero"
psql -v ON_ERROR_STOP=1 -f "$MIGRATION"
psql -v ON_ERROR_STOP=1 -f "$INDEX_MIGRATION"

echo "==> Verificar privilegios y aislamiento antes de contabilizar"
psql -v ON_ERROR_STOP=1 <<'SQL'
DO $permissions$
BEGIN
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.owner_financial_accounts'::regclass) THEN
    RAISE EXCEPTION 'RLS must be enabled on owner_financial_accounts';
  END IF;
  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='public.owner_financial_transactions'::regclass) THEN
    RAISE EXCEPTION 'RLS must be enabled on owner_financial_transactions';
  END IF;
  IF has_table_privilege('anon','public.owner_financial_accounts','SELECT')
     OR has_table_privilege('anon','public.owner_financial_transactions','SELECT')
     OR has_table_privilege('anon','public.owner_financial_entries','SELECT')
     OR has_table_privilege('anon','public.owner_financial_balance_snapshots','SELECT') THEN
    RAISE EXCEPTION 'anon must not read owner ledger tables';
  END IF;
  IF has_table_privilege('authenticated','public.owner_financial_transactions','INSERT')
     OR has_table_privilege('authenticated','public.owner_financial_transactions','UPDATE')
     OR has_table_privilege('authenticated','public.owner_financial_entries','INSERT')
     OR has_table_privilege('authenticated','public.owner_financial_entries','DELETE') THEN
    RAISE EXCEPTION 'authenticated must not mutate posted transaction rows directly';
  END IF;
  IF has_table_privilege('authenticated','public.owner_financial_accounts','DELETE') THEN
    RAISE EXCEPTION 'Accounts must not be deleted by authenticated users';
  END IF;
  IF has_column_privilege('authenticated','public.owner_financial_accounts','asset_code','UPDATE')
     OR has_column_privilege('authenticated','public.owner_financial_accounts','account_kind','UPDATE')
     OR has_column_privilege('authenticated','public.owner_financial_accounts','opening_balance_recorded_at','UPDATE') THEN
    RAISE EXCEPTION 'Account currency, type and opening date must not be directly editable';
  END IF;
  IF has_function_privilege('anon','public.owner_financial_post_transaction(jsonb)','EXECUTE')
     OR has_function_privilege('anon','public.owner_financial_reverse_transaction(uuid,text)','EXECUTE')
     OR has_function_privilege('anon','private.owner_financial_post_transaction(jsonb)','EXECUTE')
     OR has_function_privilege('anon','private.owner_financial_reverse_transaction(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'anon must not call owner ledger RPCs';
  END IF;
  IF NOT has_function_privilege('authenticated','public.owner_financial_post_transaction(jsonb)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.owner_financial_reverse_transaction(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated admin role must call owner ledger RPCs';
  END IF;
  IF (SELECT count(*) FROM pg_indexes WHERE schemaname='public' AND indexname IN (
    'owner_financial_accounts_created_by_idx',
    'owner_financial_accounts_updated_by_idx',
    'owner_financial_transactions_created_by_idx',
    'owner_financial_snapshots_created_by_idx'
  )) <> 4 THEN
    RAISE EXCEPTION 'All four owner ledger auth-user foreign keys must have indexes';
  END IF;
END
$permissions$;
SQL

echo "==> Probar cuentas, importes exactos, idempotencia, conversiones y reversión"
psql -v ON_ERROR_STOP=1 <<'SQL'
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

DO $behavior$
DECLARE
  v_cup uuid;
  v_cup_second uuid;
  v_mobile uuid;
  v_qusd uuid;
  v_coronas uuid;
  v_tx uuid;
  v_same uuid;
  v_conversion uuid;
  v_reversal uuid;
  v_payload jsonb;
  v_duplicate_rejected boolean := false;
  v_balance numeric;
  v_reversal_entries integer;
BEGIN
  INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,display_order)
  VALUES ('test_cup_a','Banco CUP prueba','CUP','cash',900)
  RETURNING id INTO v_cup;

  INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,display_order)
  VALUES ('test_cup_b','Otra cuenta CUP prueba','CUP','cash',901)
  RETURNING id INTO v_cup_second;

  INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,display_order)
  VALUES ('test_mobile','Cubacel prueba','MOBILE','mobile_credit',902)
  RETURNING id INTO v_mobile;

  INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,display_order)
  VALUES ('test_qusd','QUSD prueba','QUSD','payment_wallet',903)
  RETURNING id INTO v_qusd;

  INSERT INTO public.owner_financial_accounts(code,name,asset_code,account_kind,display_order)
  VALUES ('test_coronas','Obligación Coronas prueba','CORONA','customer_liability',904)
  RETURNING id INTO v_coronas;

  v_payload := jsonb_build_object(
    'transaction_type','opening_balance',
    'description','Saldo inicial cero para probar el sistema',
    'idempotency_key','test-opening-zero',
    'entries',jsonb_build_array(jsonb_build_object(
      'account_id',v_cup,'direction','in','amount','0'
    ))
  );
  v_tx := public.owner_financial_post_transaction(v_payload);
  v_same := public.owner_financial_post_transaction(v_payload);
  IF v_tx <> v_same THEN
    RAISE EXCEPTION 'An identical idempotent request must return the same transaction';
  END IF;

  BEGIN
    PERFORM public.owner_financial_post_transaction(
      v_payload || jsonb_build_object('description','Contenido diferente')
    );
  EXCEPTION WHEN OTHERS THEN
    v_duplicate_rejected := true;
  END;
  IF NOT v_duplicate_rejected THEN
    RAISE EXCEPTION 'Reusing an idempotency key with different payload must fail';
  END IF;

  v_payload := jsonb_build_object(
    'transaction_type','transfer',
    'description','Transferencia entre dos cuentas CUP',
    'idempotency_key','test-transfer-cup',
    'entries',jsonb_build_array(
      jsonb_build_object('account_id',v_cup,'direction','out','amount','25.125'),
      jsonb_build_object('account_id',v_cup_second,'direction','in','amount','25.125')
    )
  );
  PERFORM public.owner_financial_post_transaction(v_payload);

  v_payload := jsonb_build_object(
    'transaction_type','conversion',
    'description','Compra QUSD netos con CUP',
    'idempotency_key','test-conversion-qusd',
    'entries',jsonb_build_array(
      jsonb_build_object('account_id',v_cup,'direction','out','amount','1200'),
      jsonb_build_object('account_id',v_qusd,'direction','in','amount','1')
    )
  );
  v_conversion := public.owner_financial_post_transaction(v_payload);

  v_payload := jsonb_build_object(
    'transaction_type','mobile_resale',
    'description','Venta Cubacel por CUP',
    'idempotency_key','test-mobile-resale',
    'entries',jsonb_build_array(
      jsonb_build_object('account_id',v_mobile,'direction','out','amount','120'),
      jsonb_build_object('account_id',v_cup_second,'direction','in','amount','700')
    )
  );
  PERFORM public.owner_financial_post_transaction(v_payload);

  v_payload := jsonb_build_object(
    'transaction_type','customer_liability',
    'description','Acreditación de Coronas como obligación',
    'idempotency_key','test-customer-liability',
    'entries',jsonb_build_array(
      jsonb_build_object('account_id',v_cup,'direction','in','amount','1200'),
      jsonb_build_object('account_id',v_coronas,'direction','in','amount','1')
    )
  );
  PERFORM public.owner_financial_post_transaction(v_payload);

  v_payload := jsonb_build_object(
    'transaction_type','refund',
    'description','Devolución y reducción de obligación Coronas',
    'idempotency_key','test-customer-refund',
    'entries',jsonb_build_array(
      jsonb_build_object('account_id',v_coronas,'direction','out','amount','1'),
      jsonb_build_object('account_id',v_cup,'direction','out','amount','1200')
    )
  );
  PERFORM public.owner_financial_post_transaction(v_payload);

  INSERT INTO public.owner_financial_balance_snapshots(
    account_id,observed_amount,source,confidence,source_reference,notes
  ) VALUES (v_cup,'0','owner_manual','manual','test-snapshot','Captura sintética de saldo cero');

  v_reversal := public.owner_financial_reverse_transaction(v_conversion,'Reversión de prueba por error de captura');
  IF v_reversal IS NULL THEN
    RAISE EXCEPTION 'Reversal must return its own transaction id';
  END IF;
  IF public.owner_financial_reverse_transaction(v_conversion,'Mismo motivo') <> v_reversal THEN
    RAISE EXCEPTION 'Repeated reversal must be idempotent';
  END IF;

  SELECT count(*) INTO v_reversal_entries
  FROM public.owner_financial_entries
  WHERE transaction_id=v_reversal;
  IF v_reversal_entries <> 2 THEN
    RAISE EXCEPTION 'Reversal must copy and invert every original entry';
  END IF;

  SELECT calculated_balance INTO v_balance
  FROM public.owner_financial_account_balances
  WHERE account_id=v_cup;
  IF v_balance <> -25.125 THEN
    RAISE EXCEPTION 'The exact ledger balance was not calculated after the reversal: %',v_balance;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.owner_financial_accounts
    WHERE id=v_cup AND opening_balance_recorded_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Zero opening balance must still be recorded as initialized';
  END IF;
END
$behavior$;
RESET ROLE;
SQL

echo "==> Comprobar que una cuenta cliente no puede leer ni escribir el libro"
psql -v ON_ERROR_STOP=1 <<'SQL'
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $customer$
DECLARE v_count integer; v_denied boolean := false;
BEGIN
  SELECT count(*) INTO v_count FROM public.owner_financial_accounts;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'A customer can read the owner financial account list';
  END IF;
  SELECT count(*) INTO v_count FROM public.owner_financial_transactions;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'A customer can read owner transactions';
  END IF;
  SELECT count(*) INTO v_count FROM public.owner_financial_entries;
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'A customer can read owner transaction entries';
  END IF;
  BEGIN
    PERFORM public.owner_financial_post_transaction(
      jsonb_build_object(
        'transaction_type','income',
        'description','Intento de cliente',
        'entries',jsonb_build_array(jsonb_build_object(
          'account_id','11111111-1111-4111-8111-111111111111',
          'direction','in','amount','1'
        ))
      )
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_denied := true;
  END;
  IF NOT v_denied THEN
    RAISE EXCEPTION 'A customer was not denied the ledger RPC';
  END IF;
END
$customer$;
RESET ROLE;

SELECT 'PASS: owner financial ledger schema, security, exact amounts and reversible posting' AS integration_test;
SQL
