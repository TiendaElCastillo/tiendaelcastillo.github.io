-- Keep the Central One scheduler token out of migrations and source code.
-- Generate a random 256-bit token inside Postgres and store it encrypted in Vault.
-- The existing public RPC is an intentional boolean token gate; it never returns
-- the secret. The private validator compares against the Vault value.
BEGIN;

DO $block$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM vault.secrets WHERE name = 'central_one_sync_token'
  ) THEN
    PERFORM vault.create_secret(
      encode(extensions.gen_random_bytes(32), 'hex'),
      'central_one_sync_token',
      'High-entropy token used only by the scheduled Central One catalog sync'
    );
  END IF;
END;
$block$;

CREATE OR REPLACE FUNCTION private.is_central_one_sync_token_valid(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(
    p_token IS NOT NULL
      AND length(p_token) >= 64
      AND p_token = (
        SELECT s.decrypted_secret
        FROM vault.decrypted_secrets AS s
        WHERE s.name = 'central_one_sync_token'
        LIMIT 1
      ),
    false
  );
$function$;

REVOKE ALL ON FUNCTION private.is_central_one_sync_token_valid(text)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.is_central_one_sync_token_valid(text)
  TO service_role;

COMMIT;
