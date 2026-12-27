-- The unique indexes below enforce the same partial uniqueness constraint.
-- Keep the original index created with the BANDEC event integration.
-- This removes only the redundant index; no table rows or constraints are changed.
BEGIN;
DROP INDEX IF EXISTS public.orders_payment_confirmation_transfer_event_unique;
COMMIT;
