-- Phase 4 P1: reduce injury views to non-clinical data, gate full clinical
-- history behind the physio/owner/Developer RPC, redact future audit snapshots,
-- and close direct materialized-view reads of DOB and injury-risk fields.
begin;

create or replace view public.v_active_injuries with (security_invoker=true) as
select
  pi.id,pi.player_id,pl.full_name as player_name,pl.position as player_position,
  pl.photo_url,pi.club_id,cl.name as club_name,pi.fixture_id,pi.injury_type,
  pi.severity,pi.body_part,pi.injury_date,pi.expected_return_date,
  pi.expected_return_date-current_date as days_remaining,
  null::text as diagnosis,null::text as treatment_notes,pi.is_active
from public.player_injuries pi
join public.players pl on pl.id=pi.player_id
join public.clubs cl on cl.id=pi.club_id
where pi.is_active=true
order by pi.severity desc,pi.expected_return_date;

create or replace view public.v_player_injury_history with (security_invoker=true) as
select
  pi.id,pi.player_id,pl.full_name as player_name,cl.name as club_name,
  pi.injury_type,pi.severity,pi.body_part,pi.injury_date,
  pi.expected_return_date,pi.actual_return_date,
  pi.actual_return_date-pi.injury_date as days_out,
  null::text as diagnosis,pi.is_active,pi.cleared_at
from public.player_injuries pi
join public.players pl on pl.id=pi.player_id
join public.clubs cl on cl.id=pi.club_id
order by pi.player_id,pi.injury_date desc;

create or replace view public.v_player_injuries_medical with (security_invoker=true) as
select
  pi.id,pi.player_id,pl.full_name as player_name,pi.club_id,cl.name as club_name,
  pi.injury_type,pi.severity,pi.body_part,pi.injury_date,pi.expected_return_date,
  pi.actual_return_date,null::text as diagnosis,null::text as treatment_notes,
  null::text as medical_notes,pi.is_active,pi.cleared_at,null::text as clearance_notes,
  pi.reported_by,pi.cleared_by,pi.created_at,pi.updated_at
from public.player_injuries pi
join public.players pl on pl.id=pi.player_id
join public.clubs cl on cl.id=pi.club_id;

create or replace function public.get_player_injuries_medical(p_player_id uuid default null)
returns table (
  id uuid,player_id uuid,player_name text,club_id uuid,club_name text,fixture_id uuid,
  injury_type public.injury_type,severity public.injury_severity,body_part text,
  injury_date date,expected_return_date date,actual_return_date date,
  diagnosis text,treatment_notes text,medical_notes text,is_active boolean,
  cleared_at timestamptz,clearance_notes text,reported_by uuid,cleared_by uuid,
  created_at timestamptz,updated_at timestamptz
)
language plpgsql stable security definer set search_path=''
as $function$
declare
  v_uid uuid:=(select auth.uid());
  v_role public.user_role:=(select public.get_my_role());
begin
  if v_uid is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  return query
  select pi.id,pi.player_id,pl.full_name,pi.club_id,cl.name,pi.fixture_id,
    pi.injury_type,pi.severity,pi.body_part,pi.injury_date,pi.expected_return_date,
    pi.actual_return_date,pi.diagnosis,pi.treatment_notes,pi.medical_notes,
    pi.is_active,pi.cleared_at,pi.clearance_notes,pi.reported_by,pi.cleared_by,
    pi.created_at,pi.updated_at
  from public.player_injuries pi
  join public.players pl on pl.id=pi.player_id
  join public.clubs cl on cl.id=pi.club_id
  where (p_player_id is null or pi.player_id=p_player_id)
    and (
      v_role='developer'::public.user_role
      or pl.profile_id=v_uid
      or exists(select 1 from public.club_staff cs where cs.club_id=pi.club_id
        and cs.profile_id=v_uid and cs.is_active=true
        and cs.role='physiotherapist'::public.club_staff_role)
    )
  order by pi.injury_date desc,pi.created_at desc;
end;
$function$;
revoke all on function public.get_player_injuries_medical(uuid) from public,anon;
grant execute on function public.get_player_injuries_medical(uuid) to authenticated;

create or replace view public.v_player_injuries_medical_secure with (security_invoker=true) as
select * from public.get_player_injuries_medical(null);
revoke all on table public.v_player_injuries_medical_secure from public,anon,authenticated;
grant select on table public.v_player_injuries_medical_secure to authenticated;
revoke all on table public.v_player_injuries_medical from public,anon,authenticated;
grant select on table public.v_player_injuries_medical to authenticated;

revoke all on table public.player_injuries from public,anon,authenticated;
do $injury_acl$
declare v_cols text;
begin
  select string_agg(format('%I',column_name),', ' order by ordinal_position)
  into v_cols from information_schema.columns
  where table_schema='public' and table_name='player_injuries';
  execute format('revoke all (%s) on table public.player_injuries from public,anon,authenticated',v_cols);
end;
$injury_acl$;
grant select (
  id,player_id,club_id,fixture_id,injury_type,severity,body_part,injury_date,
  expected_return_date,actual_return_date,is_active,cleared_by,cleared_at,
  reported_by,created_at,updated_at
) on table public.player_injuries to authenticated;
drop policy if exists player_injuries_authorized_insert on public.player_injuries;
drop policy if exists player_injuries_authorized_update on public.player_injuries;

create or replace function public.audit_trigger_fn()
returns trigger language plpgsql security definer set search_path=''
as $function$
declare
  v_record_id uuid;
  v_old_values jsonb;
  v_new_values jsonb;
begin
  if TG_OP='DELETE' then
    v_record_id:=OLD.id; v_old_values:=to_jsonb(OLD); v_new_values:=null;
  elsif TG_OP='INSERT' then
    v_record_id:=NEW.id; v_old_values:=null; v_new_values:=to_jsonb(NEW);
  else
    v_record_id:=NEW.id; v_old_values:=to_jsonb(OLD); v_new_values:=to_jsonb(NEW);
  end if;

  if TG_TABLE_NAME='player_injuries' then
    if v_old_values is not null then v_old_values:=v_old_values-array['diagnosis','treatment_notes','medical_notes','clearance_notes']::text[]; end if;
    if v_new_values is not null then v_new_values:=v_new_values-array['diagnosis','treatment_notes','medical_notes','clearance_notes']::text[]; end if;
  elsif TG_TABLE_NAME='players' then
    if v_old_values is not null then v_old_values:=v_old_values-array['ic_number','ic_document_url','passport_number','date_of_birth','phone','kyc_status','kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason']::text[]; end if;
    if v_new_values is not null then v_new_values:=v_new_values-array['ic_number','ic_document_url','passport_number','date_of_birth','phone','kyc_status','kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason']::text[]; end if;
  elsif TG_TABLE_NAME='coaches' then
    if v_old_values is not null then v_old_values:=v_old_values-array['ic_number','passport_number','ic_document_url','date_of_birth','phone','kyc_status','kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason']::text[]; end if;
    if v_new_values is not null then v_new_values:=v_new_values-array['ic_number','passport_number','ic_document_url','date_of_birth','phone','kyc_status','kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason']::text[]; end if;
  elsif TG_TABLE_NAME='profiles' then
    if v_old_values is not null then v_old_values:=v_old_values-array['ic_number','passport_number','date_of_birth','phone']::text[]; end if;
    if v_new_values is not null then v_new_values:=v_new_values-array['ic_number','passport_number','date_of_birth','phone']::text[]; end if;
  end if;

  insert into public.audit_log(
    table_name,record_id,operation,old_values,new_values,changed_by,session_app,client_addr
  ) values(
    TG_TABLE_NAME,v_record_id,TG_OP,v_old_values,v_new_values,
    auth.uid(),current_setting('application_name',true),inet_client_addr()
  );
  if TG_OP='DELETE' then return OLD; end if;
  return NEW;
end;
$function$;

revoke all on table public.mv_player_search_index from public,anon,authenticated;
revoke all on table public.mv_squad_development from public,anon,authenticated;

commit;
