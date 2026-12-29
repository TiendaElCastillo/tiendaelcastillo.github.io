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
trap 'rm -f "$HELPERS"; dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

MIGRATION="supabase/migrations/20261229110000_signed_message_arrival_and_late_payment_reconciliation.sql"
HELPERS="$(mktemp)"

# Execute the actual timestamp helpers from the migration against an isolated
# PostgreSQL database. The full migration replaces live checkout and dispatch
# functions, so it is not executed against a synthetic partial schema here.
sed -n '/CREATE OR REPLACE FUNCTION private.ete_cubacel_arrival_match_at(/,/^\$function\$;/p' "$MIGRATION" > "$HELPERS"
sed -n '/CREATE OR REPLACE FUNCTION private.transfer_cup_order_date_matches(/,/^\$function\$;/p' "$MIGRATION" >> "$HELPERS"

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS private;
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
  v_result := private.ete_cubacel_arrival_match_at(v_message_5h,'messaging_style_arrival',v_now);
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - to_timestamp(v_message_5h/1000.0)))) > 0.01 THEN
    RAISE EXCEPTION 'A five-hour-offline MessagingStyle timestamp was not preserved';
  END IF;

  v_result := private.ete_cubacel_arrival_match_at(v_message_12h,'messaging_style_arrival',v_now);
  IF v_result IS NULL OR abs(extract(epoch FROM (v_result - to_timestamp(v_message_12h/1000.0)))) > 0.01 THEN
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
    ((v_today::timestamp + interval '1 day 5 hours') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Order created five hours after midnight was not accepted for prior-day transfer';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today::timestamp - interval '6 hours 1 minute') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Order before the six-hour pre-midnight bound was accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today::timestamp + interval '1 day 6 hours 1 minute') AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Order beyond the six-hour post-midnight bound was accepted';
  END IF;

  IF private.transfer_cup_order_date_matches(
    ((v_today + 1)::timestamp AT TIME ZONE 'America/Havana'), v_today
  ) THEN
    RAISE EXCEPTION 'Next-day order outside the six-hour grace window was accepted';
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
