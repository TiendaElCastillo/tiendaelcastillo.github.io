-- Rollback only if the proof-first flow is intentionally reverted.
-- Restores the previous direct insert permission and RLS policy.

GRANT INSERT ON TABLE public.orders TO authenticated;

CREATE POLICY "Pedidos: insertar propio o admin"
ON public.orders
FOR INSERT
TO authenticated
WITH CHECK (
  (SELECT private.is_admin())
  OR (
    user_id = (SELECT auth.uid())
    AND status = 'pending'
    AND payment_source = 'direct'
    AND payment_method IN ('Transferencia CUP', 'Saldo móvil', 'USDT')
  )
);
