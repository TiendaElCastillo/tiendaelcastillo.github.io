-- The scheduled catalog sync endpoint is server-to-server only.
-- The boolean token check does not need to be callable by public clients.
BEGIN;

REVOKE ALL ON FUNCTION public.authorize_central_one_sync(text)
  FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.authorize_central_one_sync(text)
  TO service_role;

COMMIT;
