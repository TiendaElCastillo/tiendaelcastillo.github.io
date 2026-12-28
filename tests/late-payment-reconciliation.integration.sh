#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="late_payment_reconciliation_test"
export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
export PGDATABASE="$TEST_DATABASE"
trap 'dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE SCHEMA IF NOT EXISTS private;
CREATE SCHEMA IF NOT EXISTS storage;

CREATE TABLE public.orders(id uuid PRIMARY KEY, created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.products(id uuid PRIMARY KEY);
CREATE TABLE private.ete_cubacel_devices(id uuid PRIMARY KEY, status text NOT NULL);
CREATE TABLE private.ete_cubacel_events(
 id uuid PRIMARY KEY,
 message_time_ms bigint NOT NULL,
 posted_at timestamptz NOT NULL,
 status text NOT NULL,
 matched_order_id uuid,
 amount numeric NOT NULL,
 sender_phone text NOT NULL
);
CREATE TABLE private.transfer_cup_events(
 id uuid PRIMARY KEY,
 operation_date date NOT NULL,
 posted_at timestamptz NOT NULL,
 status text NOT NULL,
 candidate_order_id uuid,
 amount numeric NOT NULL,
 transaction_reference text NOT NULL
);
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227230000_reconcile_late_payment_notifications.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_now timestamptz := now();
  v_message_5h bigint := (extract(epoch FROM (now() - interval '5 hours')) * 1000)::bigint;
  v_message_12h bigint := (extract(epoch FROM (now() - interval '12 hours')) * 1000)::bigint;
  v_result timestamptz;
BEGIN
  v_result := private.ete_cubacel_arrival_match_at(v_message_5h,'messaging_style_arrival',v_now);
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - (to_timestamp(v_message_5h/1000.0)))) ) > 0.01 THEN
    RAISE EXCEPTION 'A 5-hour-delayed original SMS timestamp was not preserved';
  END IF;

  v_result := private.ete_cubacel_arrival_match_at(v_message_12h,'messaging_style_arrival',v_now);
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - (to_timestamp(v_message_12h/1000.0)))) ) > 0.01 THEN
    RAISE EXCEPTION 'A 12-hour-delayed original SMS timestamp was not preserved';
  END IF;

  IF private.ete_cubacel_arrival_match_at(v_message_5h,'notification_when',v_now) IS NOT NULL THEN
    RAISE EXCEPTION 'Notification.when fallback must not be used for automatic ETECSA matching';
  END IF;
  IF private.ete_cubacel_arrival_match_at(v_message_5h,'notification_posted',v_now) IS NOT NULL THEN
    RAISE EXCEPTION 'StatusBarNotification.postTime fallback must not be used for automatic ETECSA matching';
  END IF;
  IF private.ete_cubacel_arrival_match_at(
    (extract(epoch FROM (v_now + interval '10 minutes'))*1000)::bigint,
    'messaging_style_arrival',v_now
  ) IS NOT NULL THEN
    RAISE EXCEPTION 'A message timestamp far in the future must not be trusted';
  END IF;

  IF NOT private.transfer_cup_order_date_matches(
    (date_trunc('day', now() AT TIME ZONE 'America/Havana') + interval '8 hours') AT TIME ZONE 'America/Havana',
    (now() AT TIME ZONE 'America/Havana')::date
  ) THEN
    RAISE EXCEPTION 'Transfermóvil operation-date match failed for the same Cuba calendar day';
  END IF;

  IF NOT private.transfer_cup_order_date_matches(
    (((now() AT TIME ZONE 'America/Havana')::date::timestamp - interval '1 hour') AT TIME ZONE 'America/Havana'),
    (now() AT TIME ZONE 'America/Havana')::date
  ) THEN
    RAISE EXCEPTION 'Transfermóvil one-hour pre-midnight order was not accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    (((now() AT TIME ZONE 'America/Havana')::date::timestamp - interval '6 hours 1 minute') AT TIME ZONE 'America/Havana'),
    (now() AT TIME ZONE 'America/Havana')::date
  ) THEN
    RAISE EXCEPTION 'Transfermóvil order beyond the six-hour midnight window was accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    (((now() AT TIME ZONE 'America/Havana')::date + 1)::timestamp) AT TIME ZONE 'America/Havana',
    (now() AT TIME ZONE 'America/Havana')::date
  ) THEN
    RAISE EXCEPTION 'A next-day order must not match a previous-day payment';
  END IF;

  IF private.transfer_cup_order_date_matches(
    (now() AT TIME ZONE 'America/Havana') + interval '1 day',
    (now() AT TIME ZONE 'America/Havana')::date + 1
  ) THEN
    RAISE EXCEPTION 'A future Transfermóvil operation date must not be accepted';
  END IF;
END;
$test$;

SELECT 'PASS: delayed-message timestamps and Transfermóvil operation-date windows' AS integration_test;
SQL
