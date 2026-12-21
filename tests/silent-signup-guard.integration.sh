#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

psql -v ON_ERROR_STOP=1 <<'SQL'
do $version_check$
begin
  if pg_catalog.current_setting('server_version_num')::integer / 10000 <> 17 then
    raise exception 'Expected PostgreSQL 17 for the signup guard integration test';
  end if;
end;
$version_check$;
create role supabase_auth_admin;
create role anon;
create role authenticated;
create schema auth;
create table auth.users (
  id uuid primary key,
  email text,
  raw_app_meta_data jsonb not null default '{}'::jsonb,
  email_confirmed_at timestamptz,
  confirmed_at timestamptz,
  created_at timestamptz not null default pg_catalog.now()
);

insert into auth.users(id,email,raw_app_meta_data,email_confirmed_at,confirmed_at,created_at)
values (
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'legacy-child@example.test',
  '{"provider":"email"}'::jsonb,
  null,
  null,
  pg_catalog.now() - interval '2 days'
);
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261221190000_silent_signup_bot_protection.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261221191000_autoconfirm_legacy_email_accounts.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
do $test$
declare
  result jsonb;
  device_one constant text := '11111111-1111-4111-8111-111111111111';
  device_two constant text := '22222222-2222-4222-8222-222222222222';
  device_three constant text := '33333333-3333-4333-8333-333333333333';
  shared_ip constant text := '198.51.100.10';
begin
  if not exists (
    select 1 from auth.users
    where id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      and email_confirmed_at is not null
      and confirmed_at is not null
  ) then
    raise exception 'Legacy email account was not auto-confirmed';
  end if;

  if not exists (
    select 1 from private.auth_email_confirmation_backfill_audit
    where user_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      and previous_email_confirmed_at is null
      and previous_confirmed_at is null
  ) then
    raise exception 'Legacy confirmation timestamps were not captured';
  end if;

  -- First new account from a device is allowed.
  result := private.guard_customer_signup(jsonb_build_object(
    'metadata', jsonb_build_object('uuid', pg_catalog.gen_random_uuid()::text, 'ip_address', shared_ip),
    'user', jsonb_build_object(
      'email', 'child-one@example.test',
      'user_metadata', jsonb_build_object(
        'castle_signup_device_id', device_one,
        'castle_signup_elapsed_ms', 5000,
        'castle_signup_website', ''
      )
    )
  ));
  if result <> '{}'::jsonb then raise exception 'First signup should be allowed: %', result; end if;

  -- A different account on the same device within ten minutes is rejected.
  result := private.guard_customer_signup(jsonb_build_object(
    'metadata', jsonb_build_object('uuid', pg_catalog.gen_random_uuid()::text, 'ip_address', shared_ip),
    'user', jsonb_build_object(
      'email', 'child-two@example.test',
      'user_metadata', jsonb_build_object(
        'castle_signup_device_id', device_one,
        'castle_signup_elapsed_ms', 5000,
        'castle_signup_website', ''
      )
    )
  ));
  if result #>> '{error,message}' <> 'signup_device_recent'
    or (result #>> '{error,http_code}')::integer <> 429 then
    raise exception 'Second different account on same device should be rate-limited: %', result;
  end if;

  -- Retrying the same email/device is allowed (network retry).
  result := private.guard_customer_signup(jsonb_build_object(
    'metadata', jsonb_build_object('uuid', pg_catalog.gen_random_uuid()::text, 'ip_address', shared_ip),
    'user', jsonb_build_object(
      'email', 'child-one@example.test',
      'user_metadata', jsonb_build_object(
        'castle_signup_device_id', device_one,
        'castle_signup_elapsed_ms', 5000,
        'castle_signup_website', ''
      )
    )
  ));
  if result <> '{}'::jsonb then raise exception 'Same-email retry should be allowed: %', result; end if;

  -- A second real customer sharing the same mobile IP but using another device is allowed.
  result := private.guard_customer_signup(jsonb_build_object(
    'metadata', jsonb_build_object('uuid', pg_catalog.gen_random_uuid()::text, 'ip_address', shared_ip),
    'user', jsonb_build_object(
      'email', 'child-three@example.test',
      'user_metadata', jsonb_build_object(
        'castle_signup_device_id', device_two,
        'castle_signup_elapsed_ms', 5000,
        'castle_signup_website', ''
      )
    )
  ));
  if result <> '{}'::jsonb then raise exception 'Shared IP must not block another device: %', result; end if;

  -- Honeypot content is rejected.
  result := private.guard_customer_signup(jsonb_build_object(
    'metadata', jsonb_build_object('uuid', pg_catalog.gen_random_uuid()::text, 'ip_address', '198.51.100.11'),
    'user', jsonb_build_object(
      'email', 'bot@example.test',
      'user_metadata', jsonb_build_object(
        'castle_signup_device_id', device_three,
        'castle_signup_elapsed_ms', 5000,
        'castle_signup_website', 'https://bot.invalid'
      )
    )
  ));
  if result #>> '{error,message}' <> 'signup_honeypot' then
    raise exception 'Honeypot should reject automated signup: %', result;
  end if;

  -- Logs must not store raw IP addresses or email addresses.
  if exists (
    select 1 from private.auth_signup_guard_attempts
    where ip_fingerprint = shared_ip
       or email_fingerprint = 'child-one@example.test'
  ) then
    raise exception 'Raw IP/email data must not be stored';
  end if;
end;
$test$;

select
  'PASS: legacy accounts, first signup, 10-minute device limit, same-email retry, shared IP and honeypot' as integration_test;
SQL
