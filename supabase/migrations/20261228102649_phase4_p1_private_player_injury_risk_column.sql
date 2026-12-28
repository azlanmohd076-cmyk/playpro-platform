-- The aggregated injury risk column on players is not a public/safe
-- football attribute. Use player_injury_risk_profiles with role-scoped RLS.
begin;
revoke select (injury_risk_level) on table public.players from public,anon,authenticated;
commit;
