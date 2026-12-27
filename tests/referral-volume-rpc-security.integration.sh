#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

T_TEST_DATABASE="referral_volume_rpc_security_test"
export PGDATABASE=postgres
dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$T_TEST_DATABASE"
export PGDATABASE="$T_TEST_DATABASE"
trap 'dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
END;
$roles$;
CREATE SCHEMA auth;
CREATE SCHEMA private;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
SET search_path TO ''
AS $function$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid;
$function$;

CREATE TABLE private.wallet_referral_order_rewards (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  referrer_user_id uuid NOT NULL,
  package_amount_usd numeric(18,4) NOT NULL CHECK (package_amount_usd > 0),
  reversed_at timestamptz
);

INSERT INTO private.wallet_referral_order_rewards
  (referrer_user_id,package_amount_usd,reversed_at)
VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',12.34,NULL),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',5.00,now()),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',99.00,NULL);

GRANT USAGE ON SCHEMA private TO authenticated;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227135808_harden_referral_volume_rpc_execution.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_result jsonb;
  v_public_definer boolean;
BEGIN
  IF has_function_privilege('anon','public.get_wallet_referral_purchase_volume()','EXECUTE') THEN
    RAISE EXCEPTION 'anon must not execute the public referral RPC';
  END IF;
  IF NOT has_function_privilege('authenticated','public.get_wallet_referral_purchase_volume()','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated must execute the public referral RPC';
  END IF;
  IF has_function_privilege('anon','private.wallet_referral_purchase_volume()','EXECUTE') THEN
    RAISE EXCEPTION 'anon must not execute the private helper';
  END IF;
  IF NOT has_function_privilege('authenticated','private.wallet_referral_purchase_volume()','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated must execute the no-argument private helper';
  END IF;

  SELECT prosecdef INTO v_public_definer
  FROM pg_proc
  WHERE oid='public.get_wallet_referral_purchase_volume()'::regprocedure;
  IF v_public_definer IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'The public wrapper must be SECURITY INVOKER';
  END IF;
END;
$test$;

SET ROLE authenticated;
DO $test$
DECLARE
  v_result jsonb;
  v_volume numeric;
BEGIN
  PERFORM set_config('request.jwt.claim.sub','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
  SELECT public.get_wallet_referral_purchase_volume() INTO v_result;
  v_volume := (v_result->>'purchase_volume_usd')::numeric;
  IF v_volume <> 12.34 THEN
    RAISE EXCEPTION 'User A expected 12.34, got %',v_volume;
  END IF;

  PERFORM set_config('request.jwt.claim.sub','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',true);
  SELECT public.get_wallet_referral_purchase_volume() INTO v_result;
  v_volume := (v_result->>'purchase_volume_usd')::numeric;
  IF v_volume <> 99.00 THEN
    RAISE EXCEPTION 'User B expected 99.00, got %',v_volume;
  END IF;

  PERFORM set_config('request.jwt.claim.sub','',true);
  BEGIN
    PERFORM private.wallet_referral_purchase_volume();
    RAISE EXCEPTION 'A missing user identity must be rejected';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM <> 'Debes iniciar sesión.' THEN RAISE; END IF;
  END;
END;
$test$;
RESET ROLE;

-- The migration is repeatable and keeps the wrapper invoker-secured.
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227135808_harden_referral_volume_rpc_execution.sql
psql -v ON_ERROR_STOP=1 -c "SELECT 'PASS: referral volume RPC is invoker-secured and returns only the authenticated caller volume' AS integration_test;"
