#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS private;
CREATE OR REPLACE FUNCTION private.is_central_one_sync_token_valid(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT p_token IS NOT NULL AND length(p_token) >= 64;
$function$;

CREATE OR REPLACE FUNCTION public.authorize_central_one_sync(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(private.is_central_one_sync_token_valid(p_token), false);
$function$;

GRANT EXECUTE ON FUNCTION public.authorize_central_one_sync(text)
  TO PUBLIC, anon, authenticated, service_role;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227124524_restrict_central_one_sync_authorization_to_service_role.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_oid oid := 'public.authorize_central_one_sync(text)'::regprocedure;
BEGIN
  IF has_function_privilege('anon', v_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'anon must not execute the Central One sync token gate';
  END IF;
  IF has_function_privilege('authenticated', v_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'authenticated must not execute the Central One sync token gate';
  END IF;
  IF NOT has_function_privilege('service_role', v_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'service_role must retain access to the Central One sync token gate';
  END IF;
  IF NOT has_function_privilege('postgres', v_oid, 'EXECUTE') THEN
    RAISE EXCEPTION 'postgres must retain ownership access to the Central One sync token gate';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc
    WHERE oid = v_oid
      AND prosecdef
      AND proconfig @> ARRAY['search_path=""']
  ) THEN
    RAISE EXCEPTION 'The RPC must remain SECURITY DEFINER with an empty search_path';
  END IF;
END;
$test$;

SELECT 'PASS: Central One sync token RPC is private to service_role' AS integration_test;
SQL
