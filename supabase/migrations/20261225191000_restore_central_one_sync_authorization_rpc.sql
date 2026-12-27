-- Public RPC used by the server-to-server Central One sync endpoint.
-- It only returns a boolean and delegates validation to the private token validator.
-- Keep the token itself outside this public function; staging currently uses its
-- development-only validator, while production keeps its own private secret source.

CREATE OR REPLACE FUNCTION public.authorize_central_one_sync(p_token text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT coalesce(private.is_central_one_sync_token_valid(p_token), false);
$function$;

REVOKE ALL ON FUNCTION public.authorize_central_one_sync(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.authorize_central_one_sync(text) TO anon;

COMMENT ON FUNCTION public.authorize_central_one_sync(text) IS
  'Server-to-server sync gate. Returns only whether a supplied token is valid; does not expose the token.';
