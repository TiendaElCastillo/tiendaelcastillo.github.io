-- Silent anti-bot protections for account creation.
-- This migration prepares a Supabase Auth "Before User Created" Postgres hook.
-- After applying it, activate the hook in Authentication > Hooks:
--   pg-functions://postgres/private.guard_customer_signup
--
-- Important:
-- * This hook does not require CAPTCHA or email ownership confirmation.
-- * The client-provided device ID is an anti-abuse signal, not an authorization claim.
-- * IP activity is recorded as a keyed fingerprint only. IP alone never blocks signup,
--   because many Cuban customers may share carrier-grade NAT addresses.
-- * A repeated signup with the same email/device can retry within the window.

begin;

create schema if not exists private;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists private.auth_signup_guard_secrets (
  singleton boolean primary key default true check (singleton),
  hmac_key bytea not null,
  created_at timestamptz not null default pg_catalog.clock_timestamp()
);

insert into private.auth_signup_guard_secrets(singleton, hmac_key)
values (true, extensions.gen_random_bytes(32))
on conflict (singleton) do nothing;

create table if not exists private.auth_signup_guard_attempts (
  id bigint generated always as identity primary key,
  request_id uuid,
  ip_fingerprint text,
  device_fingerprint text,
  email_fingerprint text,
  outcome text not null check (outcome in ('allowed','blocked')),
  reason text not null,
  ip_attempts_10m integer not null default 0,
  created_at timestamptz not null default pg_catalog.clock_timestamp()
);

create index if not exists auth_signup_guard_device_recent_idx
  on private.auth_signup_guard_attempts(device_fingerprint, created_at desc)
  where device_fingerprint is not null;

create index if not exists auth_signup_guard_ip_recent_idx
  on private.auth_signup_guard_attempts(ip_fingerprint, created_at desc)
  where ip_fingerprint is not null;

create index if not exists auth_signup_guard_created_idx
  on private.auth_signup_guard_attempts(created_at);

alter table private.auth_signup_guard_secrets enable row level security;
alter table private.auth_signup_guard_attempts enable row level security;

revoke all on table private.auth_signup_guard_secrets
  from public, anon, authenticated, supabase_auth_admin;
revoke all on table private.auth_signup_guard_attempts
  from public, anon, authenticated, supabase_auth_admin;

create or replace function private.guard_customer_signup(event jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_now timestamptz := pg_catalog.clock_timestamp();
  v_metadata jsonb := coalesce(event->'metadata', '{}'::jsonb);
  v_user jsonb := coalesce(event->'user', '{}'::jsonb);
  v_user_metadata jsonb := coalesce(v_user->'user_metadata', '{}'::jsonb);
  v_email text := pg_catalog.lower(pg_catalog.btrim(coalesce(v_user->>'email','')));
  v_ip_text text := nullif(pg_catalog.btrim(coalesce(v_metadata->>'ip_address','')), '');
  v_ip inet;
  v_device_id text := pg_catalog.lower(pg_catalog.btrim(coalesce(v_user_metadata->>'castle_signup_device_id','')));
  v_honeypot text := pg_catalog.btrim(coalesce(v_user_metadata->>'castle_signup_website',''));
  v_elapsed_ms integer;
  v_request_id uuid;
  v_hmac_key bytea;
  v_ip_fingerprint text;
  v_device_fingerprint text;
  v_email_fingerprint text;
  v_device_attempts integer := 0;
  v_ip_attempts integer := 0;
  v_same_email_retry boolean := false;
  v_block_reason text;
begin
  -- Retain only short-lived anti-abuse fingerprints; never store raw IPs or emails.
  delete from private.auth_signup_guard_attempts
  where created_at < v_now - interval '30 days';

  select s.hmac_key
    into v_hmac_key
  from private.auth_signup_guard_secrets s
  where s.singleton = true;

  if v_hmac_key is null then
    raise exception 'signup_guard_secret_missing';
  end if;

  begin
    v_request_id := nullif(v_metadata->>'uuid','')::uuid;
  exception when others then
    v_request_id := null;
  end;

  begin
    if v_ip_text is not null then
      v_ip := v_ip_text::inet;
    end if;
  exception when others then
    v_ip := null;
  end;

  if v_ip is not null then
    v_ip_fingerprint := pg_catalog.encode(
      extensions.hmac(pg_catalog.convert_to(v_ip::text,'UTF8'), v_hmac_key, 'sha256'),
      'hex'
    );
  end if;

  if v_email <> '' then
    v_email_fingerprint := pg_catalog.encode(
      extensions.hmac(pg_catalog.convert_to(v_email,'UTF8'), v_hmac_key, 'sha256'),
      'hex'
    );
  end if;

  if v_device_id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_device_fingerprint := pg_catalog.encode(
      extensions.hmac(pg_catalog.convert_to(v_device_id,'UTF8'), v_hmac_key, 'sha256'),
      'hex'
    );
  end if;

  if coalesce(v_user_metadata->>'castle_signup_elapsed_ms','') ~ '^[0-9]{1,7}$' then
    v_elapsed_ms := (v_user_metadata->>'castle_signup_elapsed_ms')::integer;
  end if;

  if v_honeypot <> '' then
    v_block_reason := 'honeypot_filled';
  end if;

  if v_device_fingerprint is not null then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(v_device_fingerprint, 731902)
    );

    select
      pg_catalog.count(*)::integer,
      coalesce(pg_catalog.bool_or(a.email_fingerprint = v_email_fingerprint), false)
      into v_device_attempts, v_same_email_retry
    from private.auth_signup_guard_attempts a
    where a.device_fingerprint = v_device_fingerprint
      and a.outcome = 'allowed'
      and a.created_at >= v_now - interval '10 minutes';

    if v_block_reason is null
       and v_device_attempts >= 1
       and not v_same_email_retry then
      v_block_reason := 'device_signup_cooldown';
    end if;
  end if;

  if v_ip_fingerprint is not null then
    select pg_catalog.count(*)::integer
      into v_ip_attempts
    from private.auth_signup_guard_attempts a
    where a.ip_fingerprint = v_ip_fingerprint
      and a.created_at >= v_now - interval '10 minutes';
  end if;

  insert into private.auth_signup_guard_attempts(
    request_id, ip_fingerprint, device_fingerprint, email_fingerprint,
    outcome, reason, ip_attempts_10m, created_at
  )
  values (
    v_request_id, v_ip_fingerprint, v_device_fingerprint, v_email_fingerprint,
    case when v_block_reason is null then 'allowed' else 'blocked' end,
    coalesce(v_block_reason,
      case
        when v_device_fingerprint is null then 'allowed_without_device_signal'
        when v_elapsed_ms is not null and v_elapsed_ms < 1200 then 'allowed_fast_form_signal'
        when v_ip_attempts >= 25 then 'allowed_high_shared_ip_activity'
        else 'allowed'
      end
    ),
    v_ip_attempts,
    v_now
  );

  if v_block_reason = 'honeypot_filled' then
    return pg_catalog.jsonb_build_object(
      'error', pg_catalog.jsonb_build_object(
        'http_code', 400,
        'message', 'signup_honeypot'
      )
    );
  end if;

  if v_block_reason = 'device_signup_cooldown' then
    return pg_catalog.jsonb_build_object(
      'error', pg_catalog.jsonb_build_object(
        'http_code', 429,
        'message', 'signup_device_recent'
      )
    );
  end if;

  return '{}'::jsonb;
exception
  when others then
    -- Fail open on an internal guard failure to avoid locking real customers out.
    -- Supabase Auth's own rate limits remain active; this failure is visible in DB logs.
    raise log 'Silent signup guard failed open (SQLSTATE %).', SQLSTATE;
    return '{}'::jsonb;
end;
$function$;

grant usage on schema private to supabase_auth_admin;
grant execute on function private.guard_customer_signup(jsonb) to supabase_auth_admin;
revoke execute on function private.guard_customer_signup(jsonb)
  from public, anon, authenticated;

commit;
