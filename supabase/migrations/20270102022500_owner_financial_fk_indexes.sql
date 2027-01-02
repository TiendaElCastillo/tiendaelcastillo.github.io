-- Índices específicos para las cuatro FK nuevas hacia auth.users.
-- Evitan búsquedas completas al unir o eliminar usuarios y atienden el advisor
-- de rendimiento de staging sin modificar tablas preexistentes.

CREATE INDEX IF NOT EXISTS owner_financial_accounts_created_by_idx
  ON public.owner_financial_accounts (created_by);

CREATE INDEX IF NOT EXISTS owner_financial_accounts_updated_by_idx
  ON public.owner_financial_accounts (updated_by);

CREATE INDEX IF NOT EXISTS owner_financial_transactions_created_by_idx
  ON public.owner_financial_transactions (created_by);

CREATE INDEX IF NOT EXISTS owner_financial_snapshots_created_by_idx
  ON public.owner_financial_balance_snapshots (created_by);
