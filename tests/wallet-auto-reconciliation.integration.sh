#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="wallet_auto_reconciliation_test"
MIGRATION="supabase/migrations/20261230191238_wallet_auto_reconciliation.sql"
FIXTURE="tests/fixtures/wallet-auto-reconciliation-schema.sql"
CASES="tests/fixtures/wallet-auto-reconciliation-cases.sql"

test -f "$MIGRATION"
test -f "$FIXTURE"
test -f "$CASES"

export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"

cleanup() {
  export PGDATABASE=postgres
  dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

export PGDATABASE="$TEST_DATABASE"

echo "==> Crear esquema de producción reducido para probar los contratos exactos"
psql -v ON_ERROR_STOP=1 -f "$FIXTURE"

echo "==> Aplicar la migración real de la rama en PostgreSQL aislado"
psql -v ON_ERROR_STOP=1 -f "$MIGRATION"

echo "==> Verificar columnas, índices, restricciones y permisos"
psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='wallet_deposits'
      AND column_name='payment_submethod'
  ) THEN
    RAISE EXCEPTION 'wallet_deposits.payment_submethod missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='private' AND table_name='ete_cubacel_events'
      AND column_name='matched_deposit_id'
  ) THEN
    RAISE EXCEPTION 'ETECSA matched_deposit_id missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='private' AND table_name='transfer_cup_events'
      AND column_name='candidate_deposit_id'
  ) THEN
    RAISE EXCEPTION 'Transfer candidate_deposit_id missing';
  END IF;
  IF has_function_privilege('anon','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('authenticated','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('service_role','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Privileged wallet credit function has direct grants';
  END IF;
END
$test$;
SQL

echo "==> Ejecutar escenarios ETECSA, Transfermóvil, ambigüedad y revisión manual"
psql -v ON_ERROR_STOP=1 -f "$CASES"

echo "PASS: wallet automatic reconciliation migration and scenarios"
