-- Catalog/ACL-only security regression checks. No business rows are read or changed.
do $test$
declare
  v_col text;
  v_qual text;
  v_check text;
  v_options text;
begin
  -- KYC / IC / passport / contact fields cannot be selected directly from
  -- the public player/coach tables by anon or generic authenticated clients.
  foreach v_col in array array[
    'ic_number','ic_document_url','passport_number','kyc_status',
    'kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason',
    'date_of_birth','phone'
  ] loop
    if has_column_privilege('anon','public.players',v_col,'select')
       or has_column_privilege('authenticated','public.players',v_col,'select') then
      raise exception 'Private players column remains directly selectable: %',v_col;
    end if;
  end loop;

  foreach v_col in array array[
    'ic_number','ic_document_url','passport_number','kyc_status',
    'kyc_submitted_at','kyc_verified_by','kyc_verified_at','kyc_reject_reason'
  ] loop
    if has_column_privilege('anon','public.coaches',v_col,'select')
       or has_column_privilege('authenticated','public.coaches',v_col,'select') then
      raise exception 'Private coaches column remains directly selectable: %',v_col;
    end if;
  end loop;

  if not has_column_privilege('authenticated','public.players','full_name','select')
     or not has_column_privilege('authenticated','public.players','position','select')
     or not has_column_privilege('authenticated','public.coaches','full_name','select')
     or not has_column_privilege('authenticated','public.coaches','club_id','select') then
    raise exception 'Safe football-profile/roster columns were accidentally revoked';
  end if;

  if has_table_privilege('anon','public.players','select')
     or has_table_privilege('authenticated','public.players','select')
     or has_table_privilege('anon','public.coaches','select')
     or has_table_privilege('authenticated','public.coaches','select') then
    raise exception 'Player/coach table-wide SELECT privilege was reintroduced';
  end if;

  -- Player and coach updates/creates are routed through guarded RPCs.
  if has_table_privilege('authenticated','public.players','insert')
     or has_table_privilege('authenticated','public.players','update')
     or has_table_privilege('authenticated','public.players','delete')
     or has_table_privilege('authenticated','public.coaches','insert')
     or has_table_privilege('authenticated','public.coaches','update')
     or has_table_privilege('authenticated','public.coaches','delete') then
    raise exception 'Direct player/coach DML privilege remains';
  end if;

  -- Injury SELECT must not contain an unrestricted permissive policy.
  if exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='player_injuries'
      and cmd='SELECT' and coalesce(qual,'') in ('true','(true)')
  ) then
    raise exception 'Unrestricted player_injuries SELECT policy remains';
  end if;

  select qual into v_qual from pg_policies
  where schemaname='public' and tablename='player_injuries'
    and policyname='player_injuries_authorized_read' and cmd='SELECT';
  if v_qual is null or position('player_injuries.club_id' in v_qual)=0
     or position('club_staff' in v_qual)=0 or position('is_league_admin' in v_qual)=0 then
    raise exception 'Scoped injury read policy is missing expected club/physio/league checks';
  end if;

  -- Direct writes to clinical records are not available through the table API.
  -- All changes must use an explicitly authorized server-side workflow.
  if exists (
    select 1 from pg_policies
    where schemaname='public' and tablename='player_injuries'
      and cmd in ('INSERT','UPDATE')
  ) then
    raise exception 'Direct player_injuries INSERT/UPDATE policy remains';
  end if;
  if has_table_privilege('authenticated','public.player_injuries','insert')
     or has_table_privilege('authenticated','public.player_injuries','update')
     or has_table_privilege('authenticated','public.player_injuries','delete') then
    raise exception 'Direct player_injuries DML privilege remains';
  end if;

  -- Coach access to injury risk is linked via coaches.club_id, not coaches.id.
  select qual into v_qual from pg_policies
  where schemaname='public' and tablename='player_injury_risk_profiles'
    and policyname='player_injury_risk_profiles_authorized_read';
  if v_qual is null or position('co.club_id = pl.club_id' in v_qual)=0
     or position('co.id = pl.club_id' in v_qual)>0 then
    raise exception 'Coach injury-risk club relation is incorrect';
  end if;

  -- Payment policies must be role-scoped; UPDATE must have WITH CHECK.
  if exists (
    select 1 from pg_policies
    where schemaname='public'
      and tablename in ('club_league_payments','club_payment_instalments')
      and cmd='SELECT' and coalesce(qual,'') in ('true','(true)')
  ) then
    raise exception 'Unrestricted payment SELECT policy remains';
  end if;
  if exists (
    select 1 from pg_policies
    where schemaname='public'
      and tablename in ('club_league_payments','club_payment_instalments')
      and cmd='UPDATE' and with_check is null
  ) then
    raise exception 'Payment UPDATE is missing WITH CHECK';
  end if;
  if has_table_privilege('anon','public.club_league_payments','select')
     or has_table_privilege('anon','public.club_payment_instalments','select')
     or has_table_privilege('authenticated','public.club_league_payments','delete')
     or has_table_privilege('authenticated','public.club_payment_instalments','delete') then
    raise exception 'Payment table ACL is broader than required';
  end if;

  -- Audit log is readable only through Developer RLS and never directly writable.
  select qual into v_qual from pg_policies
  where schemaname='public' and tablename='audit_log'
    and policyname='audit_log_developer_read' and cmd='SELECT';
  if v_qual is null or position('developer' in v_qual)=0 then
    raise exception 'Developer-only audit policy is missing';
  end if;
  if has_table_privilege('anon','public.audit_log','select')
     or has_table_privilege('authenticated','public.audit_log','insert')
     or has_table_privilege('authenticated','public.audit_log','update')
     or has_table_privilege('authenticated','public.audit_log','delete') then
    raise exception 'Audit log ACL is too broad';
  end if;

  -- Sensitive views must execute with invoker privileges and have no anon grant.
  foreach v_col in array array[
    'v_active_injuries','v_player_injuries_medical','v_player_injuries_public',
    'v_player_injury_history','v_club_payment_status','v_overdue_payments','v_audit_log'
  ] loop
    select array_to_string(c.reloptions,',') into v_options
    from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname=v_col and c.relkind='v';
    if coalesce(v_options,'') not like '%security_invoker=true%' then
      raise exception 'View is not security_invoker: %',v_col;
    end if;
    if has_table_privilege('anon',format('public.%I',v_col),'select') then
      raise exception 'Anonymous view SELECT remains: %',v_col;
    end if;
  end loop;
  if has_table_privilege('anon','public.v_kyc_queue','select')
     or has_table_privilege('authenticated','public.v_kyc_queue','select')
     or has_table_privilege('authenticated','public.v_player_profiles','select')
     or has_table_privilege('authenticated','public.v_player_passport_full','select') then
    raise exception 'KYC/private player view is still directly selectable';
  end if;

  -- RPCs are authenticated only; no fake table/data is required.
  if not has_function_privilege('authenticated','public.get_my_player_home_profile()','execute')
     or not has_function_privilege('authenticated','public.register_my_player(jsonb)','execute')
     or not has_function_privilege('authenticated','public.get_club_roster_players(uuid)','execute')
     or has_function_privilege('anon','public.get_my_player_home_profile()','execute')
     or has_function_privilege('anon','public.register_my_player(jsonb)','execute') then
    raise exception 'Player profile RPC grants are incorrect';
  end if;

  if not has_function_privilege('authenticated','public.deactivate_club_roster_player(uuid)','execute')
     or not has_function_privilege('authenticated','public.deactivate_club_roster_coach(uuid)','execute')
     or has_function_privilege('anon','public.deactivate_club_roster_player(uuid)','execute')
     or has_function_privilege('anon','public.deactivate_club_roster_coach(uuid)','execute') then
    raise exception 'Scoped roster deactivation RPC grants are incorrect';
  end if;

  -- Direct injury-table grants expose operational columns only; clinical notes
  -- are returned by the separate role-checked RPC.
  if has_table_privilege('anon','public.player_injuries','select')
     or has_table_privilege('authenticated','public.player_injuries','select')
     or has_table_privilege('authenticated','public.player_injuries','insert')
     or has_table_privilege('authenticated','public.player_injuries','update')
     or has_table_privilege('authenticated','public.player_injuries','delete') then
    raise exception 'Direct player_injuries table-wide privilege remains';
  end if;
  if has_column_privilege('authenticated','public.player_injuries','diagnosis','select')
     or has_column_privilege('authenticated','public.player_injuries','treatment_notes','select')
     or has_column_privilege('authenticated','public.player_injuries','medical_notes','select')
     or has_column_privilege('authenticated','public.player_injuries','clearance_notes','select')
     or not has_column_privilege('authenticated','public.player_injuries','injury_type','select') then
    raise exception 'Injury clinical columns remain directly readable or operational column was revoked';
  end if;
  if not has_function_privilege('authenticated','public.get_player_injuries_medical(uuid)','execute')
     or has_function_privilege('anon','public.get_player_injuries_medical(uuid)','execute') then
    raise exception 'Clinical injury RPC grants are incorrect';
  end if;
  if has_table_privilege('anon','public.v_player_injuries_medical_secure','select')
     or not has_table_privilege('authenticated','public.v_player_injuries_medical_secure','select')
     or has_table_privilege('anon','public.v_player_injuries_medical','select') then
    raise exception 'Secure/legacy medical view grants are incorrect';
  end if;
  if position('null::text as diagnosis' in lower(pg_get_viewdef('public.v_player_injuries_medical'::regclass,true)))=0
     or position('null::text as treatment_notes' in lower(pg_get_viewdef('public.v_player_injuries_medical'::regclass,true)))=0
     or position('null::text as medical_notes' in lower(pg_get_viewdef('public.v_player_injuries_medical'::regclass,true)))=0 then
    raise exception 'Legacy medical view exposes clinical values';
  end if;
  if position('null::text as diagnosis' in lower(pg_get_viewdef('public.v_active_injuries'::regclass,true)))=0
     or position('null::text as treatment_notes' in lower(pg_get_viewdef('public.v_active_injuries'::regclass,true)))=0
     or position('null::text as diagnosis' in lower(pg_get_viewdef('public.v_player_injury_history'::regclass,true)))=0 then
    raise exception 'Operational injury views still expose clinical text values';
  end if;
  if has_table_privilege('anon','public.mv_player_search_index','select')
     or has_table_privilege('authenticated','public.mv_player_search_index','select')
     or has_table_privilege('anon','public.mv_squad_development','select')
     or has_table_privilege('authenticated','public.mv_squad_development','select') then
    raise exception 'Private DOB or injury-risk materialized views remain directly selectable';
  end if;
  if position('medical_notes' in pg_get_functiondef('public.audit_trigger_fn()'::regprocedure))=0
     or position('ic_document_url' in pg_get_functiondef('public.audit_trigger_fn()'::regprocedure))=0 then
    raise exception 'Audit trigger does not redact identity/medical values in future snapshots';
  end if;

  if has_column_privilege('authenticated','public.players','injury_risk_level','select') then
    raise exception 'players.injury_risk_level is still directly selectable';
  end if;
  select qual into v_qual from pg_policies
  where schemaname='public' and tablename='profiles'
    and policyname='profiles: read own or developer' and cmd='SELECT';
  if v_qual is null or position('auth.uid()' in v_qual)=0
     or position('developer' in v_qual)=0
     or has_table_privilege('anon','public.profiles','select') then
    raise exception 'Profile identity row access is not owner/Developer scoped';
  end if;

  -- Both document buckets remain private; legacy unrestricted Storage policies are absent.
  if exists(select 1 from storage.buckets where id in ('player-ic-documents','payment-receipts') and public=true) then
    raise exception 'A sensitive document/receipt bucket is public';
  end if;
  if exists(select 1 from pg_policies where schemaname='storage' and tablename='objects'
      and policyname in ('ic-docs: lto read','storage: auth read receipts')) then
    raise exception 'Legacy broad Storage policy remains';
  end if;
end;
$test$;
