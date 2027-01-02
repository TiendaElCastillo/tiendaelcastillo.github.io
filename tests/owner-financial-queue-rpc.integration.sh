#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="owner_finance_queue_test"
MIGRATION_SQL="$(find supabase/migrations -maxdepth 1 -type f -name '*_owner_finance_direct_payment_queue_sources_v1.sql' -print | sort | tail -n 1)"
test -n "$MIGRATION_SQL"

export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
cleanup() {
  export PGDATABASE=postgres
  dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT
export PGDATABASE="$TEST_DATABASE"

echo "==> Preparar PostgreSQL aislado con identidades y eventos sintéticos"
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

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  role text NOT NULL CHECK (role IN ('customer','admin'))
);

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  central_one_status text NOT NULL,
  central_one_order_id uuid,
  central_one_reference_code text,
  central_one_request_id text,
  central_one_checked_at timestamptz,
  created_at timestamptz NOT NULL,
  payment_confirmed_at timestamptz,
  order_code text,
  price numeric,
  payment_source text,
  payment_method text,
  payment_submethod text,
  payment_confirmed_by uuid,
  proof_path text,
  payment_reference text,
  payment_sender_phone text,
  payment_reported_amount numeric,
  player_id_validated boolean NOT NULL DEFAULT false,
  player_id_validated_at timestamptz,
  payment_confirmation_source text,
  payment_confirmation_event_id uuid,
  payment_confirmation_transfer_event_id uuid,
  payment_confirmation_enzona_event_id uuid
);

CREATE TABLE private.ete_cubacel_events (
  id uuid PRIMARY KEY,
  status text,
  matched_order_id uuid,
  sender text,
  amount numeric,
  currency text,
  posted_at timestamptz,
  received_at timestamptz,
  sender_phone text,
  raw_private_payload text
);

CREATE TABLE private.transfer_cup_events (
  id uuid PRIMARY KEY,
  status text,
  candidate_order_id uuid,
  source_sender text,
  amount numeric,
  currency text,
  transaction_reference text,
  credit_verified_at timestamptz,
  bank_credit_event_ref text,
  posted_at timestamptz,
  received_at timestamptz,
  sender_phone text,
  recipient_account_hash text,
  recipient_account_last4 text,
  raw_private_payload text
);

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
  SELECT coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
$function$;

GRANT USAGE ON SCHEMA auth TO PUBLIC;
GRANT EXECUTE ON FUNCTION auth.jwt() TO PUBLIC;

INSERT INTO public.profiles(id,role) VALUES
  ('11111111-1111-4111-8111-111111111111','admin'),
  ('22222222-2222-4222-8222-222222222222','customer');

INSERT INTO public.orders(
  id,status,central_one_status,created_at,payment_confirmed_at,order_code,price,
  payment_source,payment_method,payment_confirmed_by,proof_path,payment_sender_phone,
  player_id_validated,player_id_validated_at,payment_confirmation_source,payment_confirmation_event_id
) VALUES (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','processing','not_submitted',
  '2027-01-02T10:00:00Z','2027-01-02T10:15:00Z','TC-ETE-01',1200,
  'direct','Saldo móvil',NULL,'private-proof/ete/test.jpg','55555555',
  true,'2027-01-02T10:10:00Z','ete_cubacel','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
);

INSERT INTO public.orders(
  id,status,central_one_status,created_at,payment_confirmed_at,order_code,price,
  payment_source,payment_method,payment_submethod,payment_confirmed_by,proof_path,
  payment_sender_phone,payment_reference,player_id_validated,player_id_validated_at,
  payment_confirmation_source,payment_confirmation_transfer_event_id
) VALUES (
  'cccccccc-cccc-4ccc-8ccc-cccccccccccc','processing','not_submitted',
  '2027-01-02T10:00:00Z','2027-01-02T10:12:00Z','TC-TRANSFER-01',1200,
  'direct','Transferencia CUP','transfermovil',NULL,'private-proof/transfer/test.jpg',
  '55555555','BANKREF12345',true,'2027-01-02T10:10:00Z',
  'transfermovil','dddddddd-dddd-4ddd-8ddd-dddddddddddd'
);

INSERT INTO private.ete_cubacel_events(
  id,status,matched_order_id,sender,amount,currency,posted_at,received_at,sender_phone,raw_private_payload
) VALUES (
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','matched',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','ETECSA',1200,'CUP',
  '2027-01-02T10:15:00Z','2027-01-02T10:17:00Z','55555555','PRIVATE SMS BODY MUST NOT LEAVE SERVER'
);

INSERT INTO private.transfer_cup_events(
  id,status,candidate_order_id,source_sender,amount,currency,transaction_reference,
  credit_verified_at,bank_credit_event_ref,posted_at,received_at,sender_phone,
  recipient_account_hash,recipient_account_last4,raw_private_payload
) VALUES (
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd','matched',
  'cccccccc-cccc-4ccc-8ccc-cccccccccccc','PAGOxMOVIL',1200,'CUP','BANKREF12345',
  '2027-01-02T10:12:00Z','BANKREF12345','2027-01-02T10:12:00Z',
  '2027-01-02T10:14:00Z','55555555','PRIVATE-ACCOUNT-HASH','1234',
  'PRIVATE TRANSFER NOTICE MUST NOT LEAVE SERVER'
);
SQL

echo "==> Crear contrato RPC de servidor (sin privilegios directos sobre inboxes privadas)"
psql -v ON_ERROR_STOP=1 -f "$MIGRATION_SQL"

echo "==> Verificar grants, aislamiento y propiedad"
psql -v ON_ERROR_STOP=1 <<'SQL'
DO $permissions$
BEGIN
  IF has_function_privilege('anon','public.owner_finance_direct_payment_queue_sources_v1(uuid,integer,integer)','EXECUTE')
     OR has_function_privilege('authenticated','public.owner_finance_direct_payment_queue_sources_v1(uuid,integer,integer)','EXECUTE')
     OR has_function_privilege('anon','owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid,integer,integer)','EXECUTE')
     OR has_function_privilege('authenticated','owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'client roles must not execute queue functions';
  END IF;
  IF NOT has_function_privilege('service_role','public.owner_finance_direct_payment_queue_sources_v1(uuid,integer,integer)','EXECUTE')
     OR NOT has_function_privilege('service_role','owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid,integer,integer)','EXECUTE') THEN
    RAISE EXCEPTION 'service_role must execute both server functions';
  END IF;
  IF NOT has_schema_privilege('service_role','owner_finance_private','USAGE')
     OR has_schema_privilege('anon','owner_finance_private','USAGE')
     OR has_schema_privilege('authenticated','owner_finance_private','USAGE') THEN
    RAISE EXCEPTION 'only service_role may resolve the dedicated implementation schema';
  END IF;
  IF has_schema_privilege('service_role','private','USAGE') THEN
    RAISE EXCEPTION 'service_role must not receive broad usage on existing private schema';
  END IF;
  IF has_table_privilege('service_role','private.ete_cubacel_events','SELECT')
     OR has_table_privilege('service_role','private.transfer_cup_events','SELECT') THEN
    RAISE EXCEPTION 'service_role must not receive direct source table access';
  END IF;
  IF NOT (SELECT prosecdef FROM pg_proc WHERE oid='owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid,integer,integer)'::regprocedure) THEN
    RAISE EXCEPTION 'isolated implementation must be SECURITY DEFINER';
  END IF;
  IF (SELECT prosecdef FROM pg_proc WHERE oid='public.owner_finance_direct_payment_queue_sources_v1(uuid,integer,integer)'::regprocedure) THEN
    RAISE EXCEPTION 'public wrapper must remain SECURITY INVOKER';
  END IF;
  IF (SELECT proconfig FROM pg_proc WHERE oid='owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid,integer,integer)'::regprocedure)
     IS DISTINCT FROM ARRAY['search_path=""']::text[] THEN
    RAISE EXCEPTION 'isolated implementation must pin an empty search_path';
  END IF;
  IF (SELECT proconfig FROM pg_proc WHERE oid='public.owner_finance_direct_payment_queue_sources_v1(uuid,integer,integer)'::regprocedure)
     IS DISTINCT FROM ARRAY['search_path=""']::text[] THEN
    RAISE EXCEPTION 'public wrapper must pin an empty search_path';
  END IF;
END
$permissions$;
SQL

echo "==> Verificar lectura limitada y segunda comprobación de administrador"
psql -v ON_ERROR_STOP=1 <<'SQL'
SET ROLE service_role;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',false);

DO $behavior$
DECLARE
  v_page jsonb;
  v_bad_admin_rejected boolean := false;
  v_bad_role_rejected boolean := false;
  v_bad_limit_rejected boolean := false;
BEGIN
  v_page := public.owner_finance_direct_payment_queue_sources_v1(
    '11111111-1111-4111-8111-111111111111',1,0
  );
  IF jsonb_array_length(v_page->'orders') <> 1
     OR jsonb_array_length(v_page->'ete_events') <> 1
     OR jsonb_array_length(v_page->'transfer_events') <> 0
     OR v_page->'has_more' <> 'true'::jsonb THEN
    RAISE EXCEPTION 'first page did not return exact ETECSA row and has_more';
  END IF;
  IF (v_page->'orders'->0->>'order_code') <> 'TC-ETE-01' THEN
    RAISE EXCEPTION 'first page ordering is incorrect';
  END IF;
  IF v_page->'orders'->0 ? 'user_id'
     OR v_page->'orders'->0 ? 'player_id'
     OR v_page->'ete_events'->0 ? 'raw_private_payload' THEN
    RAISE EXCEPTION 'source RPC returned an unnecessary sensitive field';
  END IF;

  v_page := public.owner_finance_direct_payment_queue_sources_v1(
    '11111111-1111-4111-8111-111111111111',1,1
  );
  IF jsonb_array_length(v_page->'orders') <> 1
     OR jsonb_array_length(v_page->'ete_events') <> 0
     OR jsonb_array_length(v_page->'transfer_events') <> 1
     OR v_page->'has_more' <> 'false'::jsonb
     OR (v_page->'orders'->0->>'order_code') <> 'TC-TRANSFER-01' THEN
    RAISE EXCEPTION 'second page did not return exact Transfermóvil row';
  END IF;

  BEGIN
    PERFORM public.owner_finance_direct_payment_queue_sources_v1(
      '22222222-2222-4222-8222-222222222222',1,0
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_bad_admin_rejected := true;
  END;
  IF NOT v_bad_admin_rejected THEN
    RAISE EXCEPTION 'non-admin profile must be rejected';
  END IF;

  BEGIN
    PERFORM public.owner_finance_direct_payment_queue_sources_v1(
      '11111111-1111-4111-8111-111111111111',201,0
    );
  EXCEPTION WHEN invalid_parameter_value THEN
    v_bad_limit_rejected := true;
  END;
  IF NOT v_bad_limit_rejected THEN
    RAISE EXCEPTION 'oversized limit must be rejected';
  END IF;
END
$behavior$;

SELECT set_config('request.jwt.claims','{"role":"authenticated"}',false);
DO $wrong_role$
DECLARE v_rejected boolean := false;
BEGIN
  BEGIN
    PERFORM public.owner_finance_direct_payment_queue_sources_v1(
      '11111111-1111-4111-8111-111111111111',1,0
    );
  EXCEPTION WHEN insufficient_privilege THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN RAISE EXCEPTION 'non-service JWT role must be rejected'; END IF;
END
$wrong_role$;
RESET ROLE;
SQL

echo "Queue source RPC contract tests passed."
