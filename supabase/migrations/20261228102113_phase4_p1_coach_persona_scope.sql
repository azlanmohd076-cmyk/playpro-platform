-- Follow-up: Coach may be a secondary persona on a player account.
-- Scope coach roster and risk reads through the active coaches row rather than
-- relying on profiles.role = 'coach'.
begin;

create or replace function public.get_club_roster_players(p_club_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $function$
declare
  v_role public.user_role := (select public.get_my_role());
  v_rows jsonb;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  if not (
    v_role='developer'::public.user_role
    or (v_role='club_admin'::public.user_role and public.is_club_admin(p_club_id))
    or (v_role in ('league_admin'::public.user_role,'league_founder'::public.user_role)
      and exists(select 1 from public.league_clubs lc where lc.club_id=p_club_id and lc.approved=true and public.is_league_admin(lc.league_id)))
    or exists(select 1 from public.coaches co where co.profile_id=auth.uid() and co.club_id=p_club_id and co.is_active=true)
  ) then
    raise exception 'CLUB_ROSTER_ACCESS_DENIED' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',p.id,'full_name',p.full_name,
    'age_years',case when p.date_of_birth is null then null else extract(year from age(current_date,p.date_of_birth))::integer end,
    'position',p.position,'jersey_number',p.jersey_number,'nationality',p.nationality,
    'is_active',p.is_active,'photo_url',p.photo_url,'club_id',p.club_id
  ) order by p.jersey_number nulls last,p.full_name),'[]'::jsonb)
  into v_rows from public.players p where p.club_id=p_club_id and p.is_active=true;
  return v_rows;
end;
$function$;
revoke all on function public.get_club_roster_players(uuid) from public,anon;
grant execute on function public.get_club_roster_players(uuid) to authenticated;

drop policy if exists player_injury_risk_profiles_authorized_read on public.player_injury_risk_profiles;
create policy player_injury_risk_profiles_authorized_read
  on public.player_injury_risk_profiles for select to authenticated
  using (
    (select public.get_my_role()) in ('developer'::public.user_role,'league_admin'::public.user_role,'league_founder'::public.user_role)
    or (
      (select public.get_my_role())='club_admin'::public.user_role
      and player_id in (
        select pl.id from public.players pl
        join public.clubs cl on cl.id=pl.club_id
        where cl.admin_id=(select auth.uid())
      )
    )
    or exists (
      select 1 from public.players pl
      join public.coaches co on co.club_id=pl.club_id
      where pl.id=public.player_injury_risk_profiles.player_id
        and co.profile_id=(select auth.uid()) and co.is_active=true
    )
    or player_id=(select public.get_my_player_id())
  );
commit;
