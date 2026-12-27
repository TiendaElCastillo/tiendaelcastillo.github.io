-- Preserve the production admin access model after enabling RLS in staging.
ALTER TABLE public.pricing_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_rate_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.pricing_settings FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.pricing_rate_history FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE ON TABLE public.pricing_settings TO authenticated;
GRANT SELECT, INSERT ON TABLE public.pricing_rate_history TO authenticated;

DROP POLICY IF EXISTS pricing_settings_admin_select ON public.pricing_settings;
DROP POLICY IF EXISTS pricing_settings_admin_update ON public.pricing_settings;
DROP POLICY IF EXISTS pricing_rate_history_admin_select ON public.pricing_rate_history;

DROP POLICY IF EXISTS "pricing settings admin insert" ON public.pricing_settings;
DROP POLICY IF EXISTS "pricing settings admin read" ON public.pricing_settings;
DROP POLICY IF EXISTS "pricing settings admin update" ON public.pricing_settings;
DROP POLICY IF EXISTS "pricing history admin insert" ON public.pricing_rate_history;
DROP POLICY IF EXISTS "pricing history admin read" ON public.pricing_rate_history;

CREATE POLICY "pricing settings admin insert"
ON public.pricing_settings FOR INSERT TO authenticated
WITH CHECK ((SELECT private.is_admin()));

CREATE POLICY "pricing settings admin read"
ON public.pricing_settings FOR SELECT TO authenticated
USING ((SELECT private.is_admin()));

CREATE POLICY "pricing settings admin update"
ON public.pricing_settings FOR UPDATE TO authenticated
USING ((SELECT private.is_admin()))
WITH CHECK ((SELECT private.is_admin()));

CREATE POLICY "pricing history admin insert"
ON public.pricing_rate_history FOR INSERT TO authenticated
WITH CHECK ((SELECT private.is_admin()));

CREATE POLICY "pricing history admin read"
ON public.pricing_rate_history FOR SELECT TO authenticated
USING ((SELECT private.is_admin()));
