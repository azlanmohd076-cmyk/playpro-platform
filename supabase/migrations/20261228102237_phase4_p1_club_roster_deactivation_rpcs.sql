-- Guarded roster deactivation after direct player/coach DML revocation.
begin;

create or replace function public.deactivate_club_roster_player(p_player_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare v_club_id uuid;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode='42501';
  end if;
  select p.club_id into v_club_id
  from public.players p where p.id=p_player_id for update;
  if not found then raise exception 'PLAYER_NOT_FOUND' using errcode='P0002'; end if;
  if public.get_my_role()<>'developer'::public.user_role
     and not public.is_club_admin(v_club_id) then
    raise exception 'CLUB_ADMIN_REQUIRED' using errcode='42501';
  end if;
  update public.players set is_active=false,updated_at=now() where id=p_player_id;
  return jsonb_build_object('ok',true,'player_id',p_player_id,'is_active',false);
end;
$function$;
revoke all on function public.deactivate_club_roster_player(uuid) from public,anon;
grant execute on function public.deactivate_club_roster_player(uuid) to authenticated;

create or replace function public.deactivate_club_roster_coach(p_coach_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=''
as $function$
declare v_club_id uuid;
begin
  if auth.uid() is null then
    raise exception 'AUTH_REQUIRED' using errcode='42501';
  end if;
  select c.club_id into v_club_id
  from public.coaches c where c.id=p_coach_id for update;
  if not found then raise exception 'COACH_NOT_FOUND' using errcode='P0002'; end if;
  if public.get_my_role()<>'developer'::public.user_role
     and not public.is_club_admin(v_club_id) then
    raise exception 'CLUB_ADMIN_REQUIRED' using errcode='42501';
  end if;
  update public.coaches set is_active=false,updated_at=now() where id=p_coach_id;
  return jsonb_build_object('ok',true,'coach_id',p_coach_id,'is_active',false);
end;
$function$;
revoke all on function public.deactivate_club_roster_coach(uuid) from public,anon;
grant execute on function public.deactivate_club_roster_coach(uuid) to authenticated;

commit;
