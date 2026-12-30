-- Targeted rollback snapshot before Coronas automatic deposit reconciliation.
-- Source environment: production project kfllglkfncebpknnugnx, PostgreSQL 17.11.
-- Captured 2026-12-30 using read-only catalog inspection.
-- Includes routine definitions, the wallet_deposits policy and trigger definitions.
-- Does NOT include customer data, auth data, Storage object bytes, Vault secrets or a full pg_dump.
-- Restore only after reviewing the matching migration/rollback procedure.

-- ---------------------------------------------------------------------------
-- undefined.undefined(undefined)
CREATE TRIGGER validate_wallet_deposit_before_insert BEFORE INSERT ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION validate_wallet_deposit_request()

-- ---------------------------------------------------------------------------
-- undefined.undefined(undefined)
CREATE TRIGGER wallet_deposit_customer_review_lock BEFORE UPDATE ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION private.guard_customer_wallet_deposit_after_review()

-- ---------------------------------------------------------------------------
-- RLS policy snapshot for public.wallet_deposits
-- ---------------------------------------------------------------------------
-- Trigger definitions for public.wallet_deposits
-- Trigger: validate_wallet_deposit_before_insert
CREATE TRIGGER validate_wallet_deposit_before_insert BEFORE INSERT ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION validate_wallet_deposit_request();

-- Trigger: wallet_deposit_customer_review_lock
CREATE TRIGGER wallet_deposit_customer_review_lock BEFORE UPDATE ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION private.guard_customer_wallet_deposit_after_review();
