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
cleanup() {
  rm -f "$HELPERS"
  export PGDATABASE=postgres
  dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

MIGRATION="supabase/migrations/20261229110000_signed_message_arrival_and_late_payment_reconciliation.sql"
HEARTBEAT_MIGRATION="supabase/migrations/20261229161000_add_signed_device_heartbeat.sql"
HELPERS="$(mktemp)"

# Execute the actual timestamp helpers from the migration against an isolated
# PostgreSQL database. The full migration replaces live checkout and dispatch
# functions, so it is not executed against a synthetic partial schema here.
sed -n '/CREATE OR REPLACE FUNCTION private.ete_cubacel_arrival_match_at(/,/^\$function\$;/p' "$MIGRATION" > "$HELPERS"
sed -n '/CREATE OR REPLACE FUNCTION private.transfer_cup_order_date_matches(/,/^\$function\$;/p' "$MIGRATION" >> "$HELPERS"
sed -n '/CREATE OR REPLACE FUNCTION public.ete_cubacel_device_heartbeat(/,/^\$function\$;/p' "$HEARTBEAT_MIGRATION" >> "$HELPERS"

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS private;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $jwt$
  SELECT jsonb_build_object('role','service_role');
$jwt$;
CREATE TABLE private.ete_cubacel_devices (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  last_seen_at timestamptz
);
CREATE TABLE private.ete_cubacel_nonces (
  device_id uuid NOT NULL,
  nonce uuid NOT NULL,
  fingerprint text NOT NULL UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (device_id, nonce)
);
SQL
psql -v ON_ERROR_STOP=1 -f "$HELPERS"

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_now timestamptz := now();
  v_message_5h bigint := (extract(epoch FROM (now() - interval '5 hours')) * 1000)::bigint;
  v_message_12h bigint := (extract(epoch FROM (now() - interval '12 hours')) * 1000)::bigint;
  v_today date := (now() AT TIME ZONE 'America/Havana')::date;
  v_result timestamptz;
BEGIN
  v_result := private.ete_cubacel_arrival_match_at(v_message_5h,'messaging_style_arrival',to_timestamp(v_message_5h::double precision/1000.0));
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - to_timestamp(v_message_5h::double precision/1000.0)))) > 0.01 THEN
    RAISE EXCEPTION 'A five-hour-offline MessagingStyle timestamp was not preserved';
  END IF;

  v_result := private.ete_cubacel_arrival_match_at(v_message_12h,'messaging_style_arrival',to_timestamp(v_message_12h::double precision/1000.0));
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - to_timestamp(v_message_12h::double precision/1000.0)))) > 0.01 THEN
    RAISE EXCEPTION 'A twelve-hour-offline MessagingStyle timestamp was not preserved';
  END IF;

  IF private.ete_cubacel_arrival_match_at(v_message_5h,'notification_when',v_now) IS NOT NULL THEN
    RAISE EXCEPTION 'Notification.when fallback must not auto-confirm Cubacel';
  END IF;
  IF private.ete_cubacel_arrival_match_at(v_message_5h,'notification_posted',v_now) IS NOT NULL THEN
    RAISE EXCEPTION 'StatusBarNotification.postTime fallback must not auto-confirm Cubacel';
  END IF;
  IF private.ete_cubacel_arrival_match_at(
    (extract(epoch FROM (v_now + interval '10 minutes'))*1000)::bigint,
    'messaging_style_arrival',v_now
  ) IS NOT NULL THEN
    RAISE EXCEPTION 'A future message timestamp must not be trusted';
  END IF;

  IF NOT private.transfer_cup_order_date_matches(
    ((v_today::timestamp + interval '8 hours') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Same-day PAGOxMOVIL order did not match';
  END IF;

  IF NOT private.transfer_cup_order_date_matches(
    ((v_today::timestamp - interval '1 hour') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Order created one hour before operation date was not accepted';
  END IF;

  IF NOT private.transfer_cup_order_date_matches(
    ((v_today::timestamp + interval '5 hours') AT TIME ZONE 'America/Havana'), v_today - 1
  ) THEN
    RAISE EXCEPTION 'Order created five hours after midnight was not accepted for prior-day transfer';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today::timestamp - interval '6 hours 1 minute') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Order before the six-hour pre-midnight bound was accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today::timestamp + interval '6 hours 1 minute') AT TIME ZONE 'America/Havana'), v_today - 1
  ) THEN
    RAISE EXCEPTION 'Order beyond the six-hour post-midnight bound was accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today + 1)::timestamp AT TIME ZONE 'America/Havana'), v_today + 1
  ) THEN
    RAISE EXCEPTION 'Future operation date must not be accepted';
  END IF;
END;
$test$;

SELECT 'PASS: delayed SMS arrival and Transfermóvil operation-date windows' AS integration_test;
SQL

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $heartbeat_test$
DECLARE
  v_device uuid := '11111111-1111-4111-8111-111111111111';
  v_nonce uuid := '22222222-2222-4222-8222-222222222222';
  v_first jsonb;
  v_duplicate jsonb;
  v_rejected boolean := false;
BEGIN
  INSERT INTO private.ete_cubacel_devices(id,status,last_seen_at)
  VALUES (v_device,'active',NULL);

  v_first := public.ete_cubacel_device_heartbeat(
    v_device,v_nonce,repeat('a',64),now()
  );
  IF v_first->>'ok' IS DISTINCT FROM 'true'
     OR v_first->>'active' IS DISTINCT FROM 'true'
     OR v_first->>'duplicate' IS DISTINCT FROM 'false' THEN
    RAISE EXCEPTION 'First signed heartbeat was not accepted';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices
    WHERE id=v_device AND last_seen_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Heartbeat did not update last_seen_at';
  END IF;

  v_duplicate := public.ete_cubacel_device_heartbeat(
    v_device,v_nonce,repeat('a',64),now()
  );
  IF v_duplicate->>'ok' IS DISTINCT FROM 'true'
     OR v_duplicate->>'duplicate' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Repeated heartbeat was not idempotent';
  END IF;

  BEGIN
    PERFORM public.ete_cubacel_device_heartbeat(
      v_device,'33333333-3333-4333-8333-333333333333',repeat('b',64),now()-interval '10 minutes'
    );
  EXCEPTION WHEN OTHERS THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'A stale heartbeat was accepted';
  END IF;

  UPDATE private.ete_cubacel_devices SET status='revoked' WHERE id=v_device;
  v_rejected := false;
  BEGIN
    PERFORM public.ete_cubacel_device_heartbeat(
      v_device,'44444444-4444-4444-8444-444444444444',repeat('c',64),now()
    );
  EXCEPTION WHEN OTHERS THEN
    v_rejected := true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'A revoked device heartbeat was accepted';
  END IF;
END;
$heartbeat_test$;

SELECT 'PASS: signed heartbeat updates last_seen_at without payment events' AS integration_test;
SQL
