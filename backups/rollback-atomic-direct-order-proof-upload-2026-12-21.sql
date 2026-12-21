-- Rollback for 20261221160000_atomic_direct_order_proof_upload.sql.
-- Run only after reverting the frontend to the pre-migration version.
DROP POLICY IF EXISTS "Customers replace prepared direct proofs" ON storage.objects;
DROP POLICY IF EXISTS "Customers upload prepared direct proofs" ON storage.objects;

REVOKE ALL ON FUNCTION public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prepare_direct_order_proof(uuid, text, bigint) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.can_upload_direct_order_proof(text) FROM PUBLIC, anon, authenticated;

DROP FUNCTION IF EXISTS public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text);
DROP FUNCTION IF EXISTS public.prepare_direct_order_proof(uuid, text, bigint);
DROP FUNCTION IF EXISTS private.can_upload_direct_order_proof(text);
DROP TABLE IF EXISTS private.direct_order_proof_uploads;

DROP FUNCTION IF EXISTS public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text);
DROP FUNCTION IF EXISTS private.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text);
DROP FUNCTION IF EXISTS public.prepare_direct_order_proof(uuid, text, bigint);
DROP FUNCTION IF EXISTS private.prepare_direct_order_proof(uuid, text, bigint);
