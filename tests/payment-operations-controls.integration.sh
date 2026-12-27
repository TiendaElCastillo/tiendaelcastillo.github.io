#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="payment_operations_controls_test"
export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
export PGDATABASE="$TEST_DATABASE"
trap 'dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS private;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  role text NOT NULL
);

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  order_code text,
  status text
);

CREATE TABLE private.ete_cubacel_events (
  id uuid PRIMARY KEY,
  amount numeric NOT NULL,
  currency text NOT NULL,
  sender_phone text,
  posted_at timestamptz,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL,
  match_reason text,
  matched_order_id uuid,
  last_attempt_at timestamptz
);

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
  SELECT coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}'::jsonb)
$function$;

GRANT USAGE ON SCHEMA auth TO service_role;
GRANT EXECUTE ON FUNCTION auth.jwt() TO service_role;
INSERT INTO public.profiles(id,role) VALUES
  ('11111111-1111-4111-8111-111111111111','admin'),
  ('22222222-2222-4222-8222-222222222222','customer');
INSERT INTO public.orders(id,order_code,status) VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','EC-TEST-001','processing');
INSERT INTO private.ete_cubacel_events(
  id,amount,currency,sender_phone,posted_at,received_at,status,match_reason,matched_order_id,last_attempt_at
) VALUES (
  'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',1200,'CUP','+53 5123 4567',
  now(),now(),'matched','unique_order_match',
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',now()
);
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227210000_payment_operations_controls.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $permissions$
BEGIN
  IF has_function_privilege('anon','public.central_one_dispatch_control_get(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'anon must not execute dispatch-control RPC';
  END IF;
  IF has_function_privilege('authenticated','public.ete_cubacel_list_events(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated must not execute payment-event RPC';
  END IF;
  IF NOT has_function_privilege('service_role','public.central_one_dispatch_control_get(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'service_role must execute dispatch-control RPC';
  END IF;
  IF NOT has_function_privilege('service_role','public.central_one_dispatch_control_set(uuid,boolean,text)','EXECUTE') THEN
    RAISE EXCEPTION 'service_role must execute dispatch-control setter';
  END IF;
  IF NOT has_function_privilege('service_role','public.ete_cubacel_list_events(uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'service_role must execute ETECSA event RPC';
  END IF;
END;
$permissions$;

SET ROLE service_role;
SELECT set_config('request.jwt.claims','{"role":"service_role"}',false);

DO $behavior$
DECLARE v_control jsonb; v_events jsonb;
BEGIN
  v_control := public.central_one_dispatch_control_get(NULL);
  IF v_control->>'paused' <> 'false' THEN
    RAISE EXCEPTION 'Fresh database must preserve dispatch as unpaused';
  END IF;

  v_control := public.central_one_dispatch_control_set(
    '11111111-1111-4111-8111-111111111111',true,'Prueba de parada de emergencia'
  );
  IF v_control->>'paused' <> 'true'
     OR v_control->>'reason' <> 'Prueba de parada de emergencia' THEN
    RAISE EXCEPTION 'Admin pause was not stored';
  END IF;

  v_control := public.central_one_dispatch_control_get(NULL);
  IF v_control->>'paused' <> 'true' THEN
    RAISE EXCEPTION 'Server-side dispatch reader did not observe the pause';
  END IF;

  v_control := public.central_one_dispatch_control_set(
    '11111111-1111-4111-8111-111111111111',false,NULL
  );
  IF v_control->>'paused' <> 'false' OR v_control->>'reason' IS NOT NULL THEN
    RAISE EXCEPTION 'Admin resume did not clear the pause reason';
  END IF;

  v_events := public.ete_cubacel_list_events('11111111-1111-4111-8111-111111111111');
  IF jsonb_array_length(v_events) <> 1 THEN
    RAISE EXCEPTION 'Expected one bounded ETECSA event';
  END IF;
  IF v_events->0->>'sender_last4' <> '4567' THEN
    RAISE EXCEPTION 'Sender phone was not masked to its last four digits';
  END IF;
  IF v_events->0 ? 'sender_phone' OR v_events->0 ? 'raw_sms' OR v_events->0 ? 'message_body' THEN
    RAISE EXCEPTION 'Private event RPC exposed sensitive payload';
  END IF;

  BEGIN
    PERFORM public.central_one_dispatch_control_set(
      '22222222-2222-4222-8222-222222222222',true,'customer attempt'
    );
    RAISE EXCEPTION 'Non-admin was able to pause Central One dispatch';
  EXCEPTION WHEN insufficient_privilege THEN
    NULL;
  END;
END;
$behavior$;

RESET ROLE;
SELECT 'PASS: payment operations controls, permissions and sanitized events' AS integration_test;
SQL
