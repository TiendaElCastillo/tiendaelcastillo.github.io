#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

T_TEST_DATABASE="cup_submethod_rename_test"
export PGDATABASE=postgres
dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$T_TEST_DATABASE"
export PGDATABASE="$T_TEST_DATABASE"
trap 'dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS public;
CREATE SCHEMA IF NOT EXISTS private;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  payment_submethod text
);
ALTER TABLE public.orders
  ADD CONSTRAINT orders_payment_submethod_check
  CHECK (payment_submethod IS NULL OR payment_submethod IN
    ('transfermovil','enzona','mitransfer','hipone'));

CREATE TABLE private.direct_order_proof_uploads (
  id uuid PRIMARY KEY,
  payment_submethod text
);
ALTER TABLE private.direct_order_proof_uploads
  ADD CONSTRAINT direct_order_proof_uploads_payment_submethod_check
  CHECK (payment_submethod IS NULL OR payment_submethod IN
    ('transfermovil','enzona','mitransfer','hipone'));

CREATE TABLE public.payment_methods (
  name text PRIMARY KEY,
  active boolean NOT NULL,
  instructions text NOT NULL
);

INSERT INTO public.orders(id,payment_submethod)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','hipone');
INSERT INTO private.direct_order_proof_uploads(id,payment_submethod)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','hipone');
INSERT INTO public.payment_methods(name,active,instructions)
VALUES ('Hipone',false,'Aplicación: Banca Remota; destino verificado; pantalla final y captura.');

CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_proof()
RETURNS text LANGUAGE sql SET search_path TO ''
AS $function$ SELECT 'hipone'::text; $function$;

CREATE OR REPLACE FUNCTION private.prepare_direct_order_proof()
RETURNS text LANGUAGE sql SET search_path TO ''
AS $function$ SELECT 'hipone'::text; $function$;

CREATE OR REPLACE FUNCTION private.submit_payment_proof()
RETURNS text LANGUAGE sql SET search_path TO ''
AS $function$ SELECT 'hipone'::text; $function$;

CREATE OR REPLACE FUNCTION public.guard_order_status_update()
RETURNS trigger LANGUAGE plpgsql SET search_path TO ''
AS $function$
BEGIN
  IF NEW.payment_submethod='hipone' THEN
    RAISE EXCEPTION 'legacy submethod';
  END IF;
  RETURN NEW;
END;
$function$;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227135215_rename_hipone_submethod_to_banca_remota.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_count integer;
  v_active boolean;
  v_instructions text;
  v_body text;
BEGIN
  SELECT count(*) INTO v_count FROM public.orders
  WHERE payment_submethod='banca_remota';
  IF v_count <> 1 THEN RAISE EXCEPTION 'Legacy order was not migrated'; END IF;

  SELECT count(*) INTO v_count FROM private.direct_order_proof_uploads
  WHERE payment_submethod='banca_remota';
  IF v_count <> 1 THEN RAISE EXCEPTION 'Legacy proof reservation was not migrated'; END IF;

  SELECT active,instructions INTO v_active,v_instructions
  FROM public.payment_methods WHERE name='iPhone';
  IF NOT FOUND OR v_active IS DISTINCT FROM false
     OR v_instructions NOT LIKE '%Banca Remota%' THEN
    RAISE EXCEPTION 'Legacy payment configuration was not renamed without losing its settings';
  END IF;

  INSERT INTO public.orders(id,payment_submethod)
  VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','banca_remota');

  BEGIN
    INSERT INTO public.orders(id,payment_submethod)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','hipone');
    RAISE EXCEPTION 'The obsolete identifier was still accepted by the orders constraint';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  BEGIN
    INSERT INTO private.direct_order_proof_uploads(id,payment_submethod)
    VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2','hipone');
    RAISE EXCEPTION 'The obsolete identifier was still accepted by the proof constraint';
  EXCEPTION WHEN check_violation THEN
    NULL;
  END;

  FOR v_body IN
    SELECT pg_get_functiondef(p.oid)
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname IN ('public','private') AND p.prokind IN ('f','p')
      AND p.proname IN (
        'create_direct_order_with_payment_proof',
        'prepare_direct_order_proof',
        'submit_payment_proof',
        'guard_order_status_update'
      )
  LOOP
    IF lower(v_body) LIKE '%hipone%' OR v_body NOT LIKE '%banca_remota%' THEN
      RAISE EXCEPTION 'A database routine was not converted to the canonical identifier';
    END IF;
  END LOOP;
END;
$test$;
SQL

# Running the migration a second time must be harmless and preserve the new data.
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227135215_rename_hipone_submethod_to_banca_remota.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
SELECT 'PASS: Banca Remota identifier, legacy data, payment configuration, constraints and routines' AS integration_test;
SQL
