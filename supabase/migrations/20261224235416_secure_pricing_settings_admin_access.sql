-- Enable RLS on pricing configuration/history in isolated staging.
-- Access is restricted to authenticated administrators; service_role remains server-side.
ALTER TABLE public.pricing_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pricing_rate_history ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public.pricing_settings FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.pricing_rate_history FROM PUBLIC, anon, authenticated;

GRANT SELECT, UPDATE ON TABLE public.pricing_settings TO authenticated;
GRANT SELECT ON TABLE public.pricing_rate_history TO authenticated;

DROP POLICY IF EXISTS pricing_settings_admin_select ON public.pricing_settings;
CREATE POLICY pricing_settings_admin_select
ON public.pricing_settings
FOR SELECT
TO authenticated
USING ((SELECT private.is_admin()));

DROP POLICY IF EXISTS pricing_settings_admin_update ON public.pricing_settings;
CREATE POLICY pricing_settings_admin_update
ON public.pricing_settings
FOR UPDATE
TO authenticated
USING ((SELECT private.is_admin()))
WITH CHECK ((SELECT private.is_admin()));

DROP POLICY IF EXISTS pricing_rate_history_admin_select ON public.pricing_rate_history;
CREATE POLICY pricing_rate_history_admin_select
ON public.pricing_rate_history
FOR SELECT
TO authenticated
USING ((SELECT private.is_admin()));
