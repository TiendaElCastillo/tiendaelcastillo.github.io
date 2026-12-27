-- Allow the states written by the current PAGOxMOVIL reconciler.
-- Keep legacy states so older audit records and transitional workflows remain valid.
BEGIN;

ALTER TABLE private.transfer_cup_events
  DROP CONSTRAINT IF EXISTS transfer_cup_events_status_check;

ALTER TABLE private.transfer_cup_events
  ADD CONSTRAINT transfer_cup_events_status_check
  CHECK (status IN (
    'pending',
    'matched',
    'awaiting_credit_verification',
    'manual_review_missing_sender_phone',
    'manual_review_unknown_recipient',
    'manual_review_recipient_mismatch',
    'ambiguous',
    'conflict',
    'rejected'
  ));

COMMIT;
