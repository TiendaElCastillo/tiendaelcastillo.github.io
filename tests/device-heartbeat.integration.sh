#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="signed_device_heartbeat_test"
HELPERS="$(mktemp)"
cleanup() {
  rm -f "$HELPERS"
  export PGDATABASE=postgres
  dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
export PGDATABASE="$TEST_DATABASE"

MIGRATION="supabase/migrations/20261229155000_signed_device_heartbeat.sql"
sed -n '/CREATE TABLE IF NOT EXISTS private.ete_cubacel_heartbeat_nonces/,/GRANT EXECUTE ON FUNCTION public.ete_cubacel_record_device_heartbeat/p' "$MIGRATION" > "$HELPERS"

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END;
$roles$;

CREATE SCHEMA private;
CREATE SCHEMA auth;

CREATE TABLE private.ete_cubacel_devices (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  last_seen_at timestamptz
);

CREATE TABLE private.ete_cubacel_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid,
  order_id uuid,
  device_id uuid,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
  SELECT jsonb_build_object('role','service_role');
$function$;

INSERT INTO private.ete_cubacel_devices(id,status)
VALUES
  ('00000000-0000-4000-8000-000000000001','active'),
  ('00000000-0000-4000-8000-000000000002','revoked');
SQL

psql -v ON_ERROR_STOP=1 -f "$HELPERS"

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_device constant uuid := '00000000-0000-4000-8000-000000000001';
  v_revoked constant uuid := '00000000-0000-4000-8000-000000000002';
  v_nonce constant uuid := '00000000-0000-4000-8000-000000000010';
  v_client_time bigint := (extract(epoch FROM now()) * 1000)::bigint;
  v_first jsonb;
  v_replay jsonb;
  v_first_seen timestamptz;
  v_after_seen timestamptz;
  v_failed boolean := false;
BEGIN
  v_first := public.ete_cubacel_record_device_heartbeat(v_device,v_nonce,v_client_time);
  IF v_first->>'accepted' IS DISTINCT FROM 'true'
     OR v_first->>'duplicate' IS DISTINCT FROM 'false'
     OR v_first->>'status' IS DISTINCT FROM 'active'
     OR v_first->>'last_seen_at' IS NULL THEN
    RAISE EXCEPTION 'A valid signed heartbeat did not update device presence: %',v_first;
  END IF;

  SELECT last_seen_at INTO v_first_seen
  FROM private.ete_cubacel_devices WHERE id=v_device;

  IF v_first_seen IS NULL THEN
    RAISE EXCEPTION 'last_seen_at remains NULL after a valid heartbeat';
  END IF;

  v_replay := public.ete_cubacel_record_device_heartbeat(v_device,v_nonce,v_client_time);
  SELECT last_seen_at INTO v_after_seen
  FROM private.ete_cubacel_devices WHERE id=v_device;

  IF v_replay->>'accepted' IS DISTINCT FROM 'true'
     OR v_replay->>'duplicate' IS DISTINCT FROM 'true'
     OR v_after_seen IS DISTINCT FROM v_first_seen THEN
    RAISE EXCEPTION 'Replaying the same heartbeat nonce modified device presence';
  END IF;

  IF (SELECT count(*) FROM private.ete_cubacel_audit WHERE device_id=v_device AND action='device_heartbeat') <> 1 THEN
    RAISE EXCEPTION 'A duplicate heartbeat created an extra audit row';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.ete_cubacel_record_device_heartbeat(
      v_device,
      '00000000-0000-4000-8000-000000000011',
      v_client_time - (10::bigint * 60 * 1000)
    );
  EXCEPTION WHEN OTHERS THEN
    v_failed := true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'A stale heartbeat outside the five-minute window was accepted';
  END IF;

  v_failed := false;
  BEGIN
    PERFORM public.ete_cubacel_record_device_heartbeat(
      v_revoked,
      '00000000-0000-4000-8000-000000000012',
      v_client_time
    );
  EXCEPTION WHEN OTHERS THEN
    v_failed := true;
  END;
  IF NOT v_failed THEN
    RAISE EXCEPTION 'A revoked device heartbeat was accepted';
  END IF;

  IF (SELECT count(*) FROM private.ete_cubacel_audit WHERE action='device_heartbeat') <> 1 THEN
    RAISE EXCEPTION 'An invalid heartbeat created an audit row';
  END IF;
END;
$test$;

SELECT 'PASS: signed device heartbeat updates only device presence and rejects replay/stale/revoked requests' AS integration_test;
SQL
