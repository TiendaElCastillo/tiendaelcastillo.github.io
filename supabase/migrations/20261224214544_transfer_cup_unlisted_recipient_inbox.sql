-- Preserve incoming PAGOxMOVIL notices even if the destination account is not yet allowlisted.
-- The event remains in the private review inbox; it can be retried if an administrator
-- later registers that recipient account. This does not confirm payment or dispatch orders.

ALTER TABLE private.transfer_cup_events
  DROP CONSTRAINT IF EXISTS transfer_cup_events_recipient_account_hash_fkey;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_newly_allowed_account_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.status IS DISTINCT FROM 'active' THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.transfer_cup_events e
    WHERE e.recipient_account_hash = NEW.account_hash
      AND e.status = 'manual_review_unknown_recipient'
    ORDER BY e.posted_at, e.received_at
    LIMIT 100
    FOR UPDATE SKIP LOCKED
  LOOP
    UPDATE private.transfer_cup_events
    SET status = 'pending',
        match_reason = 'recipient_account_now_allowlisted'
    WHERE id = v_event_id
      AND status = 'manual_review_unknown_recipient';

    IF FOUND THEN
      PERFORM private.transfer_cup_reconcile_event(v_event_id);
    END IF;
  END LOOP;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS transfer_cup_retry_new_account_events
  ON private.transfer_cup_recipient_accounts;

CREATE TRIGGER transfer_cup_retry_new_account_events
AFTER INSERT OR UPDATE OF status
ON private.transfer_cup_recipient_accounts
FOR EACH ROW
WHEN (NEW.status = 'active')
EXECUTE FUNCTION private.transfer_cup_reconcile_newly_allowed_account_trigger();

REVOKE ALL ON FUNCTION private.transfer_cup_reconcile_newly_allowed_account_trigger()
  FROM PUBLIC, anon, authenticated;
