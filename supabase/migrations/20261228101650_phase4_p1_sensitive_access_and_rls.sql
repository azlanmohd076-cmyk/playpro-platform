-- PlayPro Phase 4 P1: sensitive access and RLS hardening.
-- Applied to project wxalcnpsbijxfmnzswxd on 2026-12-28.
begin;

create or replace function public.get_my_player_home_profile()
returns jsonb language plpgsql stable security definer set search_path=''
as $function$
declare v_player jsonb;
begin
  if (select auth.uid()) is null then
    raise exception 'AUTH_REQUIRED' using errcode='42501';
  end if;
  select (to_jsonb(p) - array[
      'ic_number','ic_document_url','kyc_submitted_at','kyc_verified_by',
      'kyc_verified_at','kyc_reject_reason'
    ]::text[])
    || jsonb_build_object(
      'pitch_nickname',p.nickname,'dominant_foot',p.preferred_foot,
      'preferred_jersey_no',p.jersey_number,'biography',p.biography,
      'city',null,'guardian_phone',null,
      'clubs',case when c.id is null then null else jsonb_build_object('name',c.name) end
    )
  into v_player
  from public.players p left join public.clubs c on c.id=p.club_id
  where p.profile_id=(select auth.uid()) and p.is_active=true
  limit 1;
  if v_player is null then
    return jsonb_build_object('ok',false,'reason','PLAYER_NOT_FOUND','player',null);
  end if;
  return jsonb_build_object('ok',true,'player',v_player);
end;
$function$;
revoke all on function public.get_my_player_home_profile() from public,anon;
grant execute on function public.get_my_player_home_profile() to authenticated;

create or replace function public.register_my_player(p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_uid uuid := (select auth.uid());
  v_existing public.players%rowtype;
  v_id uuid;
  v_name text;
  v_preferred_name text;
  v_phone text;
  v_dob date;
  v_position public.player_position;
  v_foot public.preferred_foot;
  v_jersey integer;
  v_height integer;
  v_weight integer;
  v_doc_type text;
  v_doc_number text;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  if p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'INVALID_PLAYER_PAYLOAD' using errcode='22023';
  end if;
  select coalesce(nullif(btrim(p.full_name),''),'Pemain PlayPro')
    into v_name from public.profiles p where p.id=v_uid;
  v_name:=coalesce(nullif(btrim(p_payload->>'full_name'),''),v_name,'Pemain PlayPro');
  v_preferred_name:=coalesce(nullif(btrim(p_payload->>'preferred_name'),''),v_name);
  v_phone:=nullif(btrim(p_payload->>'phone'),'');
  v_doc_type:=lower(coalesce(nullif(btrim(p_payload->>'document_type'),''),''));
  v_doc_number:=nullif(regexp_replace(coalesce(p_payload->>'document_number',''),'[^0-9A-Za-z]','','g'),'');
  if nullif(p_payload->>'date_of_birth','') is null then
    raise exception 'DATE_OF_BIRTH_REQUIRED' using errcode='22023';
  end if;
  v_dob:=(p_payload->>'date_of_birth')::date;
  if v_dob>=current_date then raise exception 'INVALID_DATE_OF_BIRTH' using errcode='22023'; end if;
  if nullif(p_payload->>'position','') is null then
    raise exception 'POSITION_REQUIRED' using errcode='22023';
  end if;
  v_position:=(p_payload->>'position')::public.player_position;
  if nullif(p_payload->>'preferred_foot','') is not null then
    v_foot:=(p_payload->>'preferred_foot')::public.preferred_foot;
  end if;
  v_jersey:=nullif(p_payload->>'jersey_number','')::integer;
  v_height:=nullif(p_payload->>'height_cm','')::integer;
  v_weight:=nullif(p_payload->>'weight_kg','')::integer;
  if v_doc_type in ('mykad','mykid') and v_doc_number is not null
     and char_length(regexp_replace(v_doc_number,'[^0-9]','','g'))<>12 then
    raise exception 'INVALID_MYKAD_NUMBER' using errcode='22023';
  end if;

  select * into v_existing
  from public.players p where p.profile_id=v_uid
  order by p.created_at limit 1 for update;

  if v_existing.id is not null then
    if v_existing.kyc_status='verified'
      and (v_existing.date_of_birth is distinct from v_dob
        or (v_doc_type in ('mykad','mykid') and v_doc_number is not null
            and v_existing.ic_number is distinct from v_doc_number)) then
      raise exception 'VERIFIED_IDENTITY_LOCKED' using errcode='42501';
    end if;
    update public.players
    set full_name=case when v_existing.kyc_status='verified' then full_name else v_name end,
        preferred_name=v_preferred_name,
        date_of_birth=case when v_existing.kyc_status='verified' then date_of_birth else v_dob end,
        position=v_position,preferred_foot=coalesce(v_foot,preferred_foot),
        jersey_number=coalesce(v_jersey,jersey_number),height_cm=coalesce(v_height,height_cm),
        weight_kg=coalesce(v_weight,weight_kg),phone=coalesce(v_phone,phone),
        ic_number=case when v_existing.kyc_status='verified' then ic_number
          when v_doc_type in ('mykad','mykid') then coalesce(v_doc_number,ic_number)
          else ic_number end,
        updated_at=now()
    where id=v_existing.id returning id into v_id;
  else
    insert into public.players (
      profile_id,full_name,preferred_name,date_of_birth,position,preferred_foot,
      jersey_number,height_cm,weight_kg,phone,ic_number,is_active,kyc_status,passport_frame
    ) values (
      v_uid,v_name,v_preferred_name,v_dob,v_position,v_foot,v_jersey,v_height,
      v_weight,v_phone,case when v_doc_type in ('mykad','mykid') then v_doc_number else null end,
      true,'unverified','unverified'
    ) returning id into v_id;
  end if;

  return jsonb_build_object('ok',true,'success',true,'reason','PLAYER_PROFILE_SAVED','player_id',v_id,'id',v_id);
end;
$function$;
revoke all on function public.register_my_player(jsonb) from public,anon;
grant execute on function public.register_my_player(jsonb) to authenticated;

create or replace function public.update_my_player_profile(p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_uid uuid:=(select auth.uid()); v_id uuid; v_key text;
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  if p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'INVALID_PLAYER_PATCH' using errcode='22023';
  end if;
  for v_key in select jsonb_object_keys(p_payload) loop
    if v_key<>all(array[
      'preferred_name','nickname','position','preferred_foot','jersey_number',
      'height_cm','weight_kg','phone','photo_url','biography',
      'is_passport_public','scout_contact_enabled'
    ]) then
      raise exception 'FIELD_NOT_ALLOWED: %',v_key using errcode='42501';
    end if;
  end loop;
  update public.players p
  set preferred_name=case when p_payload?'preferred_name' then nullif(btrim(p_payload->>'preferred_name'),'') else p.preferred_name end,
      nickname=case when p_payload?'nickname' then nullif(btrim(p_payload->>'nickname'),'') else p.nickname end,
      position=case when p_payload?'position' then (p_payload->>'position')::public.player_position else p.position end,
      preferred_foot=case when p_payload?'preferred_foot' then (p_payload->>'preferred_foot')::public.preferred_foot else p.preferred_foot end,
      jersey_number=case when p_payload?'jersey_number' then nullif(p_payload->>'jersey_number','')::integer else p.jersey_number end,
      height_cm=case when p_payload?'height_cm' then nullif(p_payload->>'height_cm','')::smallint else p.height_cm end,
      weight_kg=case when p_payload?'weight_kg' then nullif(p_payload->>'weight_kg','')::smallint else p.weight_kg end,
      phone=case when p_payload?'phone' then nullif(btrim(p_payload->>'phone'),'') else p.phone end,
      photo_url=case when p_payload?'photo_url' then nullif(p_payload->>'photo_url','') else p.photo_url end,
      biography=case when p_payload?'biography' then nullif(p_payload->>'biography','') else p.biography end,
      is_passport_public=case when p_payload?'is_passport_public' then (p_payload->>'is_passport_public')::boolean else p.is_passport_public end,
      scout_contact_enabled=case when p_payload?'scout_contact_enabled' then (p_payload->>'scout_contact_enabled')::boolean else p.scout_contact_enabled end,
      updated_at=now()
  where p.profile_id=v_uid returning p.id into v_id;
  if v_id is null then raise exception 'PLAYER_PROFILE_NOT_FOUND' using errcode='P0002'; end if;
  return jsonb_build_object('ok',true,'player_id',v_id);
end;
$function$;
revoke all on function public.update_my_player_profile(jsonb) from public,anon;
grant execute on function public.update_my_player_profile(jsonb) to authenticated;

create or replace function public.get_club_roster_players(p_club_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $function$
declare v_role public.user_role:=(select public.get_my_role()); v_rows jsonb;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  if not (
    v_role='developer'::public.user_role
    or (v_role='club_admin'::public.user_role and public.is_club_admin(p_club_id))
    or (v_role in ('league_admin'::public.user_role,'league_founder'::public.user_role)
      and exists(select 1 from public.league_clubs lc where lc.club_id=p_club_id and lc.approved=true and public.is_league_admin(lc.league_id)))
    or (v_role='coach'::public.user_role and exists(select 1 from public.coaches co where co.profile_id=auth.uid() and co.club_id=p_club_id and co.is_active=true))
  ) then raise exception 'CLUB_ROSTER_ACCESS_DENIED' using errcode='42501'; end if;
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

create or replace function public.add_club_roster_player(
  p_club_id uuid,p_full_name text,p_date_of_birth date,
  p_position public.player_position,p_jersey_number integer default null
)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  if public.get_my_role()<>'developer'::public.user_role and not public.is_club_admin(p_club_id) then
    raise exception 'CLUB_ADMIN_REQUIRED' using errcode='42501';
  end if;
  if nullif(btrim(p_full_name),'') is null or p_date_of_birth is null
    or p_date_of_birth>=current_date or p_position is null then
    raise exception 'INVALID_ROSTER_PLAYER' using errcode='22023';
  end if;
  insert into public.players(club_id,full_name,date_of_birth,position,jersey_number,is_active)
  values(p_club_id,btrim(p_full_name),p_date_of_birth,p_position,p_jersey_number,true)
  returning id into v_id;
  return jsonb_build_object(
    'id',v_id,'full_name',btrim(p_full_name),
    'age_years',extract(year from age(current_date,p_date_of_birth))::integer,
    'position',p_position,'jersey_number',p_jersey_number,'is_active',true,'club_id',p_club_id
  );
end;
$function$;
revoke all on function public.add_club_roster_player(uuid,text,date,public.player_position,integer) from public,anon;
grant execute on function public.add_club_roster_player(uuid,text,date,public.player_position,integer) to authenticated;

alter table public.players enable row level security;
drop policy if exists "players: public read" on public.players;
drop policy if exists "players: self insert" on public.players;
drop policy if exists "players: self update" on public.players;
drop policy if exists "players: club admin insert" on public.players;
drop policy if exists "players: club admin or developer update" on public.players;
create policy players_authenticated_safe_read on public.players for select to authenticated using(true);

alter table public.coaches enable row level security;
drop policy if exists "coaches: public read" on public.coaches;
drop policy if exists "coaches: club admin insert" on public.coaches;
drop policy if exists "coaches: club admin or developer update" on public.coaches;
create policy coaches_authenticated_safe_read on public.coaches for select to authenticated using(true);

revoke all on table public.players from public,anon,authenticated;
revoke all on table public.coaches from public,anon,authenticated;
do $acl$
declare v_table record;
begin
  for v_table in
    select table_schema,table_name,string_agg(format('%I',column_name),', ' order by ordinal_position) column_list
    from information_schema.columns where table_schema='public' and table_name in ('players','coaches')
    group by table_schema,table_name
  loop
    execute format('revoke all (%s) on table %I.%I from public,anon,authenticated',
      v_table.column_list,v_table.table_schema,v_table.table_name);
  end loop;
end;
$acl$;
grant select (
  id,profile_id,full_name,preferred_name,nickname,position,photo_url,club_id,jersey_number,nationality,is_active,created_at,updated_at,
  biography,height_cm,weight_kg,dna_technical,dna_physical,dna_mental,dna_tactical,dna_goalkeeper,dna_overall,dna_band,dna_computed_at,
  potential_score,potential_category,passport_score,passport_band,passport_computed_at,is_passport_public,scout_contact_enabled,
  share_url_slug,follower_count,reputation_score,reputation_band,market_value_myr,best_position,secondary_position,playing_role,
  development_trend,scout_recommendation,pipeline_last_run,fitness_condition,match_sharpness,fatigue_level,training_load,
  morale_score,morale_band,projected_peak_dna,projected_peak_age,development_phase,injury_risk_level,last_training_date,days_since_match
) on table public.players to authenticated;
grant select (
  id,full_name,license,club_id,photo_url,profile_id,is_active,created_at,updated_at,photo_year_count,photo_year_reset,passport_frame,
  coaching_licence,years_experience,matches_coached,wins,draws,losses,coach_dna_overall,player_rating_avg,admin_rating_avg,ref_rating_avg
) on table public.coaches to authenticated;

revoke insert,update,delete on table public.profiles from public,anon,authenticated;
do $profile_acl$
declare v_cols text;
begin
  select string_agg(format('%I',column_name),', ' order by ordinal_position) into v_cols
  from information_schema.columns where table_schema='public' and table_name='profiles';
  execute format('revoke all (%s) on table public.profiles from public,anon,authenticated',v_cols);
end;
$profile_acl$;
grant update(full_name,phone,avatar_url,nationality,height_cm,weight_kg) on table public.profiles to authenticated;

alter table public.player_injuries enable row level security;
drop policy if exists "player_injuries: public read" on public.player_injuries;
drop policy if exists "player_injuries: authorized read" on public.player_injuries;
drop policy if exists "player_injuries: club admin insert" on public.player_injuries;
drop policy if exists "player_injuries: club admin update" on public.player_injuries;
revoke all on table public.player_injuries from public,anon,authenticated;
grant select,insert,update on table public.player_injuries to authenticated;
create policy player_injuries_authorized_read on public.player_injuries for select to authenticated using(
  (select public.get_my_role())='developer'::public.user_role
  or (select public.get_my_role())='league_founder'::public.user_role
  or public.is_club_admin(player_injuries.club_id)
  or exists(select 1 from public.league_clubs lc where lc.club_id=player_injuries.club_id and lc.approved=true and public.is_league_admin(lc.league_id))
  or exists(select 1 from public.club_staff cs where cs.club_id=player_injuries.club_id and cs.profile_id=(select auth.uid()) and cs.is_active=true and cs.role='physiotherapist'::public.club_staff_role)
  or exists(select 1 from public.players pl where pl.id=player_injuries.player_id and pl.profile_id=(select auth.uid()))
);
create policy player_injuries_authorized_insert on public.player_injuries for insert to authenticated with check(
  (select public.get_my_role())='developer'::public.user_role
  or ((select public.get_my_role())='club_admin'::public.user_role and public.is_club_admin(player_injuries.club_id))
  or exists(select 1 from public.club_staff cs where cs.club_id=player_injuries.club_id and cs.profile_id=(select auth.uid()) and cs.is_active=true and cs.role='physiotherapist'::public.club_staff_role)
);
create policy player_injuries_authorized_update on public.player_injuries for update to authenticated
using(
  (select public.get_my_role())='developer'::public.user_role
  or ((select public.get_my_role())='club_admin'::public.user_role and public.is_club_admin(player_injuries.club_id))
  or exists(select 1 from public.club_staff cs where cs.club_id=player_injuries.club_id and cs.profile_id=(select auth.uid()) and cs.is_active=true and cs.role='physiotherapist'::public.club_staff_role)
)
with check(
  (select public.get_my_role())='developer'::public.user_role
  or ((select public.get_my_role())='club_admin'::public.user_role and public.is_club_admin(player_injuries.club_id))
  or exists(select 1 from public.club_staff cs where cs.club_id=player_injuries.club_id and cs.profile_id=(select auth.uid()) and cs.is_active=true and cs.role='physiotherapist'::public.club_staff_role)
);

drop policy if exists "player_injury_risk_profiles: authorised read" on public.player_injury_risk_profiles;
create policy player_injury_risk_profiles_authorized_read on public.player_injury_risk_profiles for select to authenticated using(
  (select public.get_my_role()) in ('developer'::public.user_role,'league_admin'::public.user_role,'league_founder'::public.user_role)
  or ((select public.get_my_role())='club_admin'::public.user_role and player_id in(
    select pl.id from public.players pl join public.clubs cl on cl.id=pl.club_id where cl.admin_id=(select auth.uid())
  ))
  or ((select public.get_my_role())='coach'::public.user_role and exists(
    select 1 from public.players pl join public.coaches co on co.club_id=pl.club_id
    where pl.id=public.player_injury_risk_profiles.player_id and co.profile_id=(select auth.uid()) and co.is_active=true
  ))
  or player_id=(select public.get_my_player_id())
);

alter table public.club_league_payments enable row level security;
alter table public.club_payment_instalments enable row level security;
drop policy if exists "clp: public read" on public.club_league_payments;
drop policy if exists "clp: club admin insert" on public.club_league_payments;
drop policy if exists "clp: club admin or league admin update" on public.club_league_payments;
drop policy if exists "cpi: public read" on public.club_payment_instalments;
drop policy if exists "cpi: club admin or league admin insert" on public.club_payment_instalments;
drop policy if exists "cpi: club admin or league admin update" on public.club_payment_instalments;
revoke all on table public.club_league_payments from public,anon,authenticated;
revoke all on table public.club_payment_instalments from public,anon,authenticated;
grant select,insert,update on table public.club_league_payments to authenticated;
grant select,insert,update on table public.club_payment_instalments to authenticated;
create policy clp_authorized_read on public.club_league_payments for select to authenticated using(
  (select public.get_my_role())='developer'::public.user_role or public.is_club_admin(club_id) or public.is_league_admin(league_id)
);
create policy clp_authorized_insert on public.club_league_payments for insert to authenticated with check(
  (select public.get_my_role())='developer'::public.user_role or public.is_club_admin(club_id) or public.is_league_admin(league_id)
);
create policy clp_authorized_update on public.club_league_payments for update to authenticated
using((select public.get_my_role())='developer'::public.user_role or public.is_club_admin(club_id) or public.is_league_admin(league_id))
with check((select public.get_my_role())='developer'::public.user_role or public.is_club_admin(club_id) or public.is_league_admin(league_id));
create policy cpi_authorized_read on public.club_payment_instalments for select to authenticated using(
  (select public.get_my_role())='developer'::public.user_role
  or exists(select 1 from public.club_league_payments clp where clp.id=club_payment_instalments.payment_id and (public.is_club_admin(clp.club_id) or public.is_league_admin(clp.league_id)))
);
create policy cpi_authorized_insert on public.club_payment_instalments for insert to authenticated with check(
  (select public.get_my_role())='developer'::public.user_role
  or exists(select 1 from public.club_league_payments clp where clp.id=club_payment_instalments.payment_id and (public.is_club_admin(clp.club_id) or public.is_league_admin(clp.league_id)))
);
create policy cpi_authorized_update on public.club_payment_instalments for update to authenticated
using((select public.get_my_role())='developer'::public.user_role
  or exists(select 1 from public.club_league_payments clp where clp.id=club_payment_instalments.payment_id and (public.is_club_admin(clp.club_id) or public.is_league_admin(clp.league_id))))
with check((select public.get_my_role())='developer'::public.user_role
  or exists(select 1 from public.club_league_payments clp where clp.id=club_payment_instalments.payment_id and (public.is_club_admin(clp.club_id) or public.is_league_admin(clp.league_id))));

alter view public.v_active_injuries set(security_invoker=true);
alter view public.v_player_injuries_medical set(security_invoker=true);
alter view public.v_player_injuries_public set(security_invoker=true);
alter view public.v_player_injury_history set(security_invoker=true);
alter view public.v_club_payment_status set(security_invoker=true);
alter view public.v_overdue_payments set(security_invoker=true);
alter view public.v_audit_log set(security_invoker=true);
revoke all on table public.v_active_injuries,public.v_player_injuries_medical,public.v_player_injuries_public,
  public.v_player_injury_history,public.v_club_payment_status,public.v_overdue_payments,public.v_audit_log
from public,anon,authenticated;
grant select on table public.v_active_injuries,public.v_player_injuries_medical,public.v_player_injuries_public,
  public.v_player_injury_history,public.v_club_payment_status,public.v_overdue_payments,public.v_audit_log
to authenticated;
revoke all on table public.v_kyc_queue,public.v_player_profiles,public.v_player_passport_full from public,anon,authenticated;

alter table public.audit_log enable row level security;
drop policy if exists "audit_log: deny direct write" on public.audit_log;
drop policy if exists "audit_log: developer read" on public.audit_log;
revoke all on table public.audit_log from public,anon,authenticated;
grant select on table public.audit_log to authenticated;
create policy audit_log_developer_read on public.audit_log for select to authenticated
using((select public.get_my_role())='developer'::public.user_role);

drop policy if exists "ic-docs: authorised upload" on storage.objects;
drop policy if exists "ic-docs: lto read" on storage.objects;
create policy ic_documents_owner_upload on storage.objects for insert to authenticated
with check(bucket_id='player-ic-documents' and auth.uid() is not null and (storage.foldername(name))[1]=auth.uid()::text);
create policy ic_documents_owner_or_reviewer_read on storage.objects for select to authenticated
using(bucket_id='player-ic-documents' and (
  owner=auth.uid() or owner_id=auth.uid()::text
  or (select public.get_my_role()) in ('developer'::public.user_role,'technical_assessor'::public.user_role)
));
drop policy if exists "storage: auth read receipts" on storage.objects;
drop policy if exists "storage: club admin upload receipts" on storage.objects;
create policy payment_receipts_owner_upload on storage.objects for insert to authenticated
with check(bucket_id='payment-receipts' and auth.uid() is not null and (storage.foldername(name))[1]=auth.uid()::text);
create policy payment_receipts_owner_or_developer_read on storage.objects for select to authenticated
using(bucket_id='payment-receipts' and (
  owner=auth.uid() or owner_id=auth.uid()::text
  or (select public.get_my_role())='developer'::public.user_role
));

create or replace function public.submit_player_kyc(p_player_id uuid,p_ic_number text,p_document_url text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_role public.user_role:=(select public.get_my_role());
  v_player record;
  v_clean_ic text;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  select p.id,p.profile_id,p.club_id,p.kyc_status into v_player
  from public.players p where p.id=p_player_id for update;
  if not found then return jsonb_build_object('ok',false,'error','Pemain tidak dijumpai'); end if;
  if v_player.kyc_status='verified' then return jsonb_build_object('ok',false,'error','KYC sudah disahkan'); end if;
  if not (
    v_role='developer'::public.user_role or v_player.profile_id=auth.uid()
    or (v_role='club_admin'::public.user_role and public.is_club_admin(v_player.club_id))
    or (v_role='coach'::public.user_role and exists(
      select 1 from public.coaches co where co.profile_id=auth.uid() and co.club_id=v_player.club_id and co.is_active=true
    ))
  ) then raise exception 'PLAYER_KYC_SCOPE_DENIED' using errcode='42501'; end if;
  v_clean_ic:=regexp_replace(coalesce(p_ic_number,''),'[^0-9]','','g');
  if char_length(v_clean_ic)<>12 then return jsonb_build_object('ok',false,'error','Nombor IC tidak sah — mesti 12 digit'); end if;
  if p_document_url is not null and not exists(
    select 1 from storage.objects o where o.bucket_id='player-ic-documents' and o.name=p_document_url
      and (o.owner=auth.uid() or o.owner_id=auth.uid()::text)
  ) then raise exception 'KYC_DOCUMENT_NOT_OWNED' using errcode='42501'; end if;
  update public.players set ic_number=p_ic_number,ic_document_url=p_document_url,
    kyc_status='submitted',kyc_submitted_at=now(),kyc_reject_reason=null,updated_at=now()
  where id=p_player_id;
  return jsonb_build_object('ok',true,'player_id',p_player_id,'message','Dokumen IC dihantar untuk semakan.');
end;
$function$;
revoke all on function public.submit_player_kyc(uuid,text,text) from public,anon;
grant execute on function public.submit_player_kyc(uuid,text,text) to authenticated;
revoke all on function public.verify_player_kyc(uuid,boolean,text,text) from public,anon;
grant execute on function public.verify_player_kyc(uuid,boolean,text,text) to authenticated;

commit;
