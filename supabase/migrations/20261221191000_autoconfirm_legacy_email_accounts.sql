-- Existing email accounts that were left pending confirmation.
-- This matches the store owner's decision that a Gmail ownership click must
-- not be required to access the store.
-- Preserve the previous confirmation timestamps privately so the operation
-- can be audited or reversed if a specific account needs investigation.

begin;

create table if not exists private.auth_email_confirmation_backfill_audit (
  user_id uuid primary key,
  previous_email_confirmed_at timestamptz,
  previous_confirmed_at timestamptz,
  captured_at timestamptz not null default pg_catalog.clock_timestamp()
);

alter table private.auth_email_confirmation_backfill_audit enable row level security;
revoke all on table private.auth_email_confirmation_backfill_audit
  from public, anon, authenticated, supabase_auth_admin;

insert into private.auth_email_confirmation_backfill_audit(
  user_id, previous_email_confirmed_at, previous_confirmed_at
)
select
  u.id,
  u.email_confirmed_at,
  u.confirmed_at
from auth.users u
where u.email is not null
  and coalesce(u.raw_app_meta_data->>'provider','') = 'email'
  and u.email_confirmed_at is null
on conflict (user_id) do nothing;

update auth.users u
set
  email_confirmed_at = coalesce(u.email_confirmed_at, u.confirmed_at, u.created_at, pg_catalog.now()),
  confirmed_at = coalesce(u.confirmed_at, u.email_confirmed_at, u.created_at, pg_catalog.now())
where u.email is not null
  and coalesce(u.raw_app_meta_data->>'provider','') = 'email'
  and u.email_confirmed_at is null;

commit;
