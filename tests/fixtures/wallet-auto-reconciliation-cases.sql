-- End-to-end SQL assertions against the actual wallet auto-reconciliation migration.

INSERT INTO private.ete_cubacel_devices(id,status)
VALUES ('10000000-0000-4000-8000-000000000001','active');

INSERT INTO private.transfer_cup_recipient_accounts(account_hash,bank_code,status)
VALUES (repeat('a',64),'BANDEC','active');

-- Use a deterministic customer identity for the insert-validation trigger.
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);

-- First ETECSA wallet deposit: exact signed amount + payer + one candidate.
INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,status,created_at,
  credited_amount,exchange_rate,sender_phone
) VALUES (
  '20000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  255,'MOBILE','Saldo móvil','payment_review',now(),
  1,255,'+5350000000'
);
INSERT INTO storage.objects(bucket_id,name)
VALUES ('payment-proofs','proofs/ete-one.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES (
  '20000000-0000-4000-8000-000000000001',
  '30000000-0000-4000-8000-000000000001',
  'proofs/ete-one.webp'
);
UPDATE public.wallet_deposits
SET status='payment_review',sender_phone='+5350000000'
WHERE id='20000000-0000-4000-8000-000000000001';
INSERT INTO private.ete_cubacel_events(
  id,device_id,fingerprint,sender,amount,currency,sender_phone,
  package_name,message_time_ms,posted_at,status,message_time_source
) VALUES (
  '40000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  repeat('1',64),'ETECSA',255,'CUP','50000000',
  'com.android.messaging',
  (extract(epoch FROM now())*1000)::bigint,
  now(),'pending','messaging_style_arrival'
);

DO $ete_credit$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.ete_cubacel_reconcile_event(
    '40000000-0000-4000-8000-000000000001'
  );
  IF v_result->>'status' IS DISTINCT FROM 'matched'
     OR v_result->>'deposit_id' IS DISTINCT FROM '20000000-0000-4000-8000-000000000001'
     OR v_result->>'credit_verified' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Unique ETECSA wallet deposit was not credited: %',v_result;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_deposits
    WHERE id='20000000-0000-4000-8000-000000000001'
      AND status='approved'
      AND payment_confirmation_source='ete_cubacel'
      AND payment_confirmation_ete_event_id='40000000-0000-4000-8000-000000000001'
      AND welcome_bonus_amount=0.03
  ) THEN
    RAISE EXCEPTION 'ETECSA automatic deposit did not preserve the one-time 3%% bonus and event link';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_transactions
    WHERE deposit_id='20000000-0000-4000-8000-000000000001'
      AND kind='deposit' AND amount=1.03 AND currency='USD'
  ) THEN
    RAISE EXCEPTION 'ETECSA wallet credit was not inserted atomically with its 3%% bonus';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_events
    WHERE id='40000000-0000-4000-8000-000000000001'
      AND status='matched'
      AND matched_deposit_id='20000000-0000-4000-8000-000000000001'
      AND matched_order_id IS NULL
  ) THEN
    RAISE EXCEPTION 'ETECSA event did not link exclusively to the wallet deposit';
  END IF;

  -- A replay cannot credit the same deposit twice.
  PERFORM private.ete_cubacel_reconcile_event(
    '40000000-0000-4000-8000-000000000001'
  );
  IF (SELECT count(*) FROM public.wallet_transactions
      WHERE deposit_id='20000000-0000-4000-8000-000000000001')<>1 THEN
    RAISE EXCEPTION 'Replayed ETECSA event credited the wallet twice';
  END IF;
END;
$ete_credit$;

SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);

-- A direct game order plus a matching wallet deposit is globally ambiguous:
-- neither destination can consume the same signed event.
INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,status,created_at,
  credited_amount,exchange_rate,sender_phone
) VALUES (
  '20000000-0000-4000-8000-000000000002',
  '30000000-0000-4000-8000-000000000002',
  255,'MOBILE','Saldo móvil','payment_review',now(),
  1,255,'+5350000001'
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/ete-ambiguous.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES (
  '20000000-0000-4000-8000-000000000002',
  '30000000-0000-4000-8000-000000000002',
  'proofs/ete-ambiguous.webp'
);
UPDATE public.wallet_deposits
SET status='payment_review',sender_phone='+5350000001'
WHERE id='20000000-0000-4000-8000-000000000002';
INSERT INTO public.orders(
  id,order_code,user_id,payment_method,payment_source,status,price,
  payment_sender_phone,proof_path,created_at
) VALUES (
  '60000000-0000-4000-8000-000000000001',
  'TEC-AMBIG-01',
  '30000000-0000-4000-8000-000000000099',
  'Saldo móvil','direct','payment_review',255,
  '50000001','proofs/game-order-ete.webp',now()
);
INSERT INTO storage.objects(bucket_id,name)
VALUES ('payment-proofs','proofs/game-order-ete.webp');

INSERT INTO private.ete_cubacel_events(
  id,device_id,fingerprint,sender,amount,currency,sender_phone,
  package_name,message_time_ms,posted_at,status,message_time_source
) VALUES (
  '40000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000001',
  repeat('2',64),'ETECSA',255,'CUP','50000001',
  'com.android.messaging',(extract(epoch FROM now())*1000)::bigint,
  now(),'pending','messaging_style_arrival'
);

-- A customer may not alter a deposit once it has reached payment_review.
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000002',false);
DO $customer_lock$
DECLARE v_rejected boolean:=false;
BEGIN
  BEGIN
    UPDATE public.wallet_deposits
    SET amount=999
    WHERE id='20000000-0000-4000-8000-000000000002';
  EXCEPTION WHEN raise_exception THEN
    v_rejected:=true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'Customer was able to modify a wallet deposit after proof submission';
  END IF;
END;
$customer_lock$;
RESET ROLE;

DO $ete_ambiguous$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.ete_cubacel_reconcile_event(
    '40000000-0000-4000-8000-000000000002'
  );
  IF v_result->>'status' IS DISTINCT FROM 'ambiguous' THEN
    RAISE EXCEPTION 'A game-order + wallet-deposit collision was not marked ambiguous: %',v_result;
  END IF;
  IF (SELECT status FROM private.ete_cubacel_events
      WHERE id='40000000-0000-4000-8000-000000000002')<>'ambiguous'
     OR (SELECT status FROM public.wallet_deposits
         WHERE id='20000000-0000-4000-8000-000000000002')<>'payment_review'
     OR EXISTS (SELECT 1 FROM public.wallet_transactions
                WHERE deposit_id='20000000-0000-4000-8000-000000000002') THEN
    RAISE EXCEPTION 'Ambiguous ETECSA event credited or consumed one of its destinations';
  END IF;
END;
$ete_ambiguous$;

SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000003',false);

-- Multiple matching wallet deposits are also ambiguous, even for one customer.
INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,status,created_at,
  credited_amount,exchange_rate,sender_phone
) VALUES
  ('20000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000003',300,'MOBILE','Saldo móvil','payment_review',now(),1.17,255,'+5350000002'),
  ('20000000-0000-4000-8000-000000000004','30000000-0000-4000-8000-000000000003',300,'MOBILE','Saldo móvil','payment_review',now(),1.17,255,'+5350000002');
INSERT INTO storage.objects(bucket_id,name) VALUES
  ('payment-proofs','proofs/ete-multi-a.webp'),
  ('payment-proofs','proofs/ete-multi-b.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path) VALUES
  ('20000000-0000-4000-8000-000000000003','30000000-0000-4000-8000-000000000003','proofs/ete-multi-a.webp'),
  ('20000000-0000-4000-8000-000000000004','30000000-0000-4000-8000-000000000003','proofs/ete-multi-b.webp');
UPDATE public.wallet_deposits
SET status='payment_review',sender_phone='+5350000002'
WHERE id IN (
  '20000000-0000-4000-8000-000000000003',
  '20000000-0000-4000-8000-000000000004'
);
INSERT INTO private.ete_cubacel_events(
  id,device_id,fingerprint,sender,amount,currency,sender_phone,
  package_name,message_time_ms,posted_at,status,message_time_source
) VALUES (
  '40000000-0000-4000-8000-000000000003',
  '10000000-0000-4000-8000-000000000001',
  repeat('3',64),'ETECSA',300,'CUP','50000002',
  'com.android.messaging',(extract(epoch FROM now())*1000)::bigint,
  now(),'pending','messaging_style_arrival'
);

DO $ete_multi$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.ete_cubacel_reconcile_event(
    '40000000-0000-4000-8000-000000000003'
  );
  IF v_result->>'status' IS DISTINCT FROM 'ambiguous' THEN
    RAISE EXCEPTION 'Two wallet-deposit candidates were not marked ambiguous: %',v_result;
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.wallet_transactions
    WHERE deposit_id IN (
      '20000000-0000-4000-8000-000000000003',
      '20000000-0000-4000-8000-000000000004'
    )
  ) THEN
    RAISE EXCEPTION 'A multiple-candidate ETECSA event credited a wallet deposit';
  END IF;
END;
$ete_multi$;

SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000004',false);

-- PAGOxMOVIL may auto-credit only the transfermovil submethod. EnZona,
-- MiTransfer and iPhone remain outside the candidate query.
INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,payment_submethod,status,created_at,
  credited_amount,exchange_rate,payment_reference
) VALUES (
  '20000000-0000-4000-8000-000000000005',
  '30000000-0000-4000-8000-000000000004',
  1200,'CUP','Transferencia CUP','enzona','payment_review',now(),
  1,1200,'ENZONA777777'
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/enzona-manual.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES ('20000000-0000-4000-8000-000000000005','30000000-0000-4000-8000-000000000004','proofs/enzona-manual.webp');
UPDATE public.wallet_deposits
SET status='payment_review',payment_reference='ENZONA777777'
WHERE id='20000000-0000-4000-8000-000000000005';
INSERT INTO private.transfer_cup_events(
  id,device_id,fingerprint,amount,currency,sender_phone,
  recipient_account_hash,recipient_account_last4,transaction_reference,
  operation_date,package_name,message_time_ms,posted_at,status
) VALUES (
  '50000000-0000-4000-8000-000000000001',
  '10000000-0000-4000-8000-000000000001',
  repeat('4',64),1200,'CUP','50000004',
  repeat('a',64),'1234','ENZONA777777',CURRENT_DATE,
  'cu.transfermovil',(extract(epoch FROM now())*1000)::bigint,now(),'pending'
);

DO $manual_isolation$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.transfer_cup_reconcile_event(
    '50000000-0000-4000-8000-000000000001'
  );
  IF v_result->>'status' IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'EnZona must remain pending in the manual Transfermóvil isolation path: %',v_result;
  END IF;
  IF (SELECT status FROM private.transfer_cup_events
      WHERE id='50000000-0000-4000-8000-000000000001')<>'pending'
     OR (SELECT status FROM public.wallet_deposits
         WHERE id='20000000-0000-4000-8000-000000000005')<>'payment_review'
     OR EXISTS (SELECT 1 FROM public.wallet_transactions
                WHERE deposit_id='20000000-0000-4000-8000-000000000005') THEN
    RAISE EXCEPTION 'Manual EnZona deposit was modified by the automatic reconciler';
  END IF;
END;
$manual_isolation$;

SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000005',false);

-- Exact, signed PAGOxMOVIL recipient + amount + reference + payer phone
-- credits one Transfermóvil wallet deposit and stores its unique event link.
INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,payment_submethod,status,created_at,
  credited_amount,exchange_rate,payment_reference,sender_phone
) VALUES (
  '20000000-0000-4000-8000-000000000006',
  '30000000-0000-4000-8000-000000000005',
  1200,'CUP','Transferencia CUP','transfermovil','payment_review',now(),
  1,1200,'BANDEC888888','+5350000005'
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/transfer-auto.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES ('20000000-0000-4000-8000-000000000006','30000000-0000-4000-8000-000000000005','proofs/transfer-auto.webp');
UPDATE public.wallet_deposits
SET status='payment_review',payment_reference='BANDEC888888',sender_phone='+5350000005'
WHERE id='20000000-0000-4000-8000-000000000006';
INSERT INTO private.transfer_cup_events(
  id,device_id,fingerprint,amount,currency,sender_phone,
  recipient_account_hash,recipient_account_last4,transaction_reference,
  operation_date,package_name,message_time_ms,posted_at,status
) VALUES (
  '50000000-0000-4000-8000-000000000002',
  '10000000-0000-4000-8000-000000000001',
  repeat('5',64),1200,'CUP','50000005',
  repeat('a',64),'1234','BANDEC888888',CURRENT_DATE,
  'cu.transfermovil',(extract(epoch FROM now())*1000)::bigint,now(),'pending'
);

DO $transfer_credit$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.transfer_cup_reconcile_event(
    '50000000-0000-4000-8000-000000000002'
  );
  IF v_result->>'status' IS DISTINCT FROM 'matched'
     OR v_result->>'deposit_id' IS DISTINCT FROM '20000000-0000-4000-8000-000000000006'
     OR v_result->>'credit_verified' IS DISTINCT FROM 'true' THEN
    RAISE EXCEPTION 'Exact PAGOxMOVIL wallet deposit was not credited: %',v_result;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_deposits
    WHERE id='20000000-0000-4000-8000-000000000006'
      AND status='approved'
      AND payment_confirmation_source='transfermovil'
      AND payment_confirmation_transfer_event_id='50000000-0000-4000-8000-000000000002'
      AND welcome_bonus_amount=0.03
  ) THEN
    RAISE EXCEPTION 'Transfermóvil deposit lost its one-time first-deposit bonus or event link';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_events
    WHERE id='50000000-0000-4000-8000-000000000002'
      AND status='matched'
      AND candidate_deposit_id='20000000-0000-4000-8000-000000000006'
      AND candidate_order_id IS NULL
      AND credit_verified_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'PAGOxMOVIL event did not link exclusively to the wallet deposit';
  END IF;
END;
$transfer_credit$;

-- A same-reference and same-amount order with a different payer phone
-- must remain a conflict; the wallet deposit must not bypass this old guard.
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000007',false);

INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,payment_submethod,status,created_at,
  credited_amount,exchange_rate,payment_reference,sender_phone
) VALUES (
  '20000000-0000-4000-8000-000000000009',
  '30000000-0000-4000-8000-000000000007',
  900,'CUP','Transferencia CUP','transfermovil','payment_review',now(),
  0.75,1200,'BANDEC-MISMATCH-01','+5350000008'
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/transfer-mismatch-wallet.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES ('20000000-0000-4000-8000-000000000009','30000000-0000-4000-8000-000000000007','proofs/transfer-mismatch-wallet.webp');
UPDATE public.wallet_deposits
SET status='payment_review',payment_reference='BANDEC-MISMATCH-01',sender_phone='+5350000008'
WHERE id='20000000-0000-4000-8000-000000000009';

INSERT INTO public.orders(
  id,order_code,user_id,payment_method,payment_submethod,payment_source,status,
  price,payment_reference,payment_sender_phone,created_at
) VALUES (
  '60000000-0000-4000-8000-000000000002',
  'TEC-TR-MISMATCH',
  '30000000-0000-4000-8000-000000000008',
  'Transferencia CUP','transfermovil','direct','payment_review',
  900,'BANDEC-MISMATCH-01','+5350000009',now()
);

INSERT INTO private.transfer_cup_events(
  id,device_id,fingerprint,amount,currency,sender_phone,
  recipient_account_hash,recipient_account_last4,transaction_reference,
  operation_date,package_name,message_time_ms,posted_at,status
) VALUES (
  '50000000-0000-4000-8000-000000000004',
  '10000000-0000-4000-8000-000000000001',
  repeat('8',64),900,'CUP','50000008',
  repeat('a',64),'1234','BANDEC-MISMATCH-01',CURRENT_DATE,
  'cu.transfermovil',(extract(epoch FROM now())*1000)::bigint,now(),'pending'
);

DO $transfer_mismatch$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.transfer_cup_reconcile_event('50000000-0000-4000-8000-000000000004');
  IF v_result->>'status' IS DISTINCT FROM 'conflict'
     OR v_result->>'reason' IS DISTINCT FROM 'payer_sender_phone_mismatch' THEN
    RAISE EXCEPTION 'Wrong-payer Transfermóvil reference did not remain a conflict: %',v_result;
  END IF;
  IF (SELECT status FROM public.wallet_deposits
      WHERE id='20000000-0000-4000-8000-000000000009')<>'payment_review'
     OR EXISTS (SELECT 1 FROM public.wallet_transactions
                WHERE deposit_id='20000000-0000-4000-8000-000000000009') THEN
    RAISE EXCEPTION 'Wrong-payer Transfermóvil event incorrectly credited a wallet deposit';
  END IF;
END;
$transfer_mismatch$;

-- An exact Transfermóvil order plus an exact wallet deposit is globally
-- ambiguous even when the payer, reference and amount are identical.
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000009',false);

INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,payment_submethod,status,created_at,
  credited_amount,exchange_rate,payment_reference,sender_phone
) VALUES (
  '20000000-0000-4000-8000-000000000010',
  '30000000-0000-4000-8000-000000000009',
  600,'CUP','Transferencia CUP','transfermovil','payment_review',now(),
  0.5,1200,'BANDEC-CROSS-01','+5350000010'
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/transfer-cross-wallet.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES ('20000000-0000-4000-8000-000000000010','30000000-0000-4000-8000-000000000009','proofs/transfer-cross-wallet.webp');
UPDATE public.wallet_deposits
SET status='payment_review',payment_reference='BANDEC-CROSS-01',sender_phone='+5350000010'
WHERE id='20000000-0000-4000-8000-000000000010';

INSERT INTO public.orders(
  id,order_code,user_id,payment_method,payment_submethod,payment_source,status,
  price,payment_reference,payment_sender_phone,created_at
) VALUES (
  '60000000-0000-4000-8000-000000000003',
  'TEC-TR-CROSS',
  '30000000-0000-4000-8000-000000000010',
  'Transferencia CUP','transfermovil','direct','payment_review',
  600,'BANDEC-CROSS-01','+5350000010',now()
);
INSERT INTO private.transfer_cup_events(
  id,device_id,fingerprint,amount,currency,sender_phone,
  recipient_account_hash,recipient_account_last4,transaction_reference,
  operation_date,package_name,message_time_ms,posted_at,status
) VALUES (
  '50000000-0000-4000-8000-000000000005',
  '10000000-0000-4000-8000-000000000001',
  repeat('9',64),600,'CUP','50000010',
  repeat('a',64),'1234','BANDEC-CROSS-01',CURRENT_DATE,
  'cu.transfermovil',(extract(epoch FROM now())*1000)::bigint,now(),'pending'
);

DO $transfer_cross_ambiguous$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.transfer_cup_reconcile_event('50000000-0000-4000-8000-000000000005');
  IF v_result->>'status' IS DISTINCT FROM 'ambiguous' THEN
    RAISE EXCEPTION 'Exact Transfermóvil order + wallet deposit was not marked ambiguous: %',v_result;
  END IF;
  IF (SELECT status FROM public.wallet_deposits
      WHERE id='20000000-0000-4000-8000-000000000010')<>'payment_review'
     OR EXISTS (SELECT 1 FROM public.wallet_transactions
                WHERE deposit_id='20000000-0000-4000-8000-000000000010') THEN
    RAISE EXCEPTION 'Exact cross-destination Transfermóvil collision credited the wallet';
  END IF;
  IF (SELECT status FROM public.orders WHERE id='60000000-0000-4000-8000-000000000003')<>'payment_review' THEN
    RAISE EXCEPTION 'Exact cross-destination Transfermóvil collision confirmed the game order';
  END IF;
END;
$transfer_cross_ambiguous$;

-- Automatic credit helpers cannot be called directly by browser or mobile roles.
DO $permissions$
BEGIN
  IF has_function_privilege('authenticated','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('anon','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE')
     OR has_function_privilege('service_role','private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'A client/service role can execute the privileged wallet credit helper directly';
  END IF;
END;
$permissions$;

-- One event cannot point to a game order and a wallet deposit at the same time.
DO $single_target$
DECLARE v_rejected boolean:=false;
BEGIN
  BEGIN
    UPDATE private.ete_cubacel_events
    SET matched_order_id='60000000-0000-4000-8000-000000000001',
        matched_deposit_id='20000000-0000-4000-8000-000000000001'
    WHERE id='40000000-0000-4000-8000-000000000001';
  EXCEPTION WHEN check_violation THEN
    v_rejected:=true;
  END;
  IF NOT v_rejected THEN
    RAISE EXCEPTION 'A single ETECSA event accepted two payment destinations';
  END IF;
END;
$single_target$;

-- Event arrives before the customer creates/submits the wallet deposit.
-- The deposit proof trigger must retry the pending event and link it afterwards.
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);

INSERT INTO private.ete_cubacel_events(
  id,device_id,fingerprint,sender,amount,currency,sender_phone,
  package_name,message_time_ms,posted_at,status,message_time_source
) VALUES (
  '40000000-0000-4000-8000-000000000004',
  '10000000-0000-4000-8000-000000000001',
  repeat('6',64),'ETECSA',510,'CUP','50000006',
  'com.android.messaging',(extract(epoch FROM now())*1000)::bigint,
  now(),'pending','messaging_style_arrival'
);

DO $ete_event_first$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.ete_cubacel_reconcile_event(
    '40000000-0000-4000-8000-000000000004'
  );
  IF v_result->>'status' IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'An ETECSA event without a submitted deposit must remain pending: %',v_result;
  END IF;
END;
$ete_event_first$;

INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,status,created_at
) VALUES (
  '20000000-0000-4000-8000-000000000007',
  '30000000-0000-4000-8000-000000000001',
  510,'MOBILE','Saldo móvil','pending',now()
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/ete-event-first.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES (
  '20000000-0000-4000-8000-000000000007',
  '30000000-0000-4000-8000-000000000001',
  'proofs/ete-event-first.webp'
);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000001',false);
SELECT private.submit_wallet_deposit_proofs(
  '20000000-0000-4000-8000-000000000007',
  ARRAY['proofs/ete-event-first.webp'],
  NULL,
  '+5350000006',
  NULL,
  NULL
);
RESET ROLE;

DO $ete_deposit_second$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_deposits
    WHERE id='20000000-0000-4000-8000-000000000007'
      AND status='approved'
      AND payment_confirmation_source='ete_cubacel'
      AND payment_confirmation_ete_event_id='40000000-0000-4000-8000-000000000004'
      AND welcome_bonus_amount=0
  ) THEN
    RAISE EXCEPTION 'The event-first ETECSA deposit was not retried or reused the 3%% bonus';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_transactions
    WHERE deposit_id='20000000-0000-4000-8000-000000000007'
      AND amount=2 AND kind='deposit'
  ) THEN
    RAISE EXCEPTION 'The event-first ETECSA wallet deposit has the wrong credited amount';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_events
    WHERE id='40000000-0000-4000-8000-000000000004'
      AND status='matched'
      AND matched_deposit_id='20000000-0000-4000-8000-000000000007'
  ) THEN
    RAISE EXCEPTION 'The deposit trigger did not reconcile the earlier ETECSA event';
  END IF;
END;
$ete_deposit_second$;

-- Transfermóvil event-first path: a newly submitted proof causes a pending
-- signed bank notice to be reconciled and credited exactly once.
SELECT set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000006',false);

INSERT INTO private.transfer_cup_events(
  id,device_id,fingerprint,amount,currency,sender_phone,
  recipient_account_hash,recipient_account_last4,transaction_reference,
  operation_date,package_name,message_time_ms,posted_at,status
) VALUES (
  '50000000-0000-4000-8000-000000000003',
  '10000000-0000-4000-8000-000000000001',
  repeat('7',64),1200,'CUP','50000007',
  repeat('a',64),'1234','BANDEC999999',CURRENT_DATE,
  'cu.transfermovil',(extract(epoch FROM now())*1000)::bigint,now(),'pending'
);

DO $transfer_event_first$
DECLARE v_result jsonb;
BEGIN
  v_result:=private.transfer_cup_reconcile_event(
    '50000000-0000-4000-8000-000000000003'
  );
  IF v_result->>'status' IS DISTINCT FROM 'pending' THEN
    RAISE EXCEPTION 'A PAGOxMOVIL event without a submitted deposit must remain pending: %',v_result;
  END IF;
END;
$transfer_event_first$;

INSERT INTO public.wallet_deposits(
  id,user_id,amount,currency,payment_method,payment_submethod,status,created_at
) VALUES (
  '20000000-0000-4000-8000-000000000008',
  '30000000-0000-4000-8000-000000000006',
  1200,'CUP','Transferencia CUP','transfermovil','pending',now()
);
INSERT INTO storage.objects(bucket_id,name) VALUES ('payment-proofs','proofs/transfer-event-first.webp');
INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
VALUES (
  '20000000-0000-4000-8000-000000000008',
  '30000000-0000-4000-8000-000000000006',
  'proofs/transfer-event-first.webp'
);
UPDATE public.wallet_deposits
SET status='payment_review',payment_reference='BANDEC999999',sender_phone='+5350000007'
WHERE id='20000000-0000-4000-8000-000000000008';

DO $transfer_deposit_second$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.wallet_deposits
    WHERE id='20000000-0000-4000-8000-000000000008'
      AND status='approved'
      AND payment_confirmation_source='transfermovil'
      AND payment_confirmation_transfer_event_id='50000000-0000-4000-8000-000000000003'
      AND welcome_bonus_amount=0.03
  ) THEN
    RAISE EXCEPTION 'The event-first Transfermóvil deposit was not auto-approved';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_events
    WHERE id='50000000-0000-4000-8000-000000000003'
      AND status='matched'
      AND candidate_deposit_id='20000000-0000-4000-8000-000000000008'
      AND candidate_order_id IS NULL
      AND credit_verified_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'The wallet deposit proof trigger did not reconcile the earlier PAGOxMOVIL event';
  END IF;
END;
$transfer_deposit_second$;

SELECT 'PASS: automatic Coronas deposits, one-time bonus, ambiguity, manual isolation and exclusive event links' AS integration_test;
