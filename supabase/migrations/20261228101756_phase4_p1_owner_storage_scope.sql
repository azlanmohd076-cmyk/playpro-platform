-- Follow-up to Phase 4 P1: keep KYC document ownership compatible
-- with Storage owner and owner_id metadata variants and guard passport updates
-- after a player KYC verification.
begin;

create or replace function public.register_my_player(p_payload jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_uid uuid:=(select auth.uid());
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
  if p_payload is null or jsonb_typeof(p_payload)<>'object' then raise exception 'INVALID_PLAYER_PAYLOAD' using errcode='22023'; end if;
  select coalesce(nullif(btrim(p.full_name),''),'Pemain PlayPro') into v_name from public.profiles p where p.id=v_uid;
  v_name:=coalesce(nullif(btrim(p_payload->>'full_name'),''),v_name,'Pemain PlayPro');
  v_preferred_name:=coalesce(nullif(btrim(p_payload->>'preferred_name'),''),v_name);
  v_phone:=nullif(btrim(p_payload->>'phone'),'');
  v_doc_type:=lower(coalesce(nullif(btrim(p_payload->>'document_type'),''),''));
  v_doc_number:=nullif(regexp_replace(coalesce(p_payload->>'document_number',''),'[^0-9A-Za-z]','','g'),'');
  if nullif(p_payload->>'date_of_birth','') is null then raise exception 'DATE_OF_BIRTH_REQUIRED' using errcode='22023'; end if;
  v_dob:=(p_payload->>'date_of_birth')::date;
  if v_dob>=current_date then raise exception 'INVALID_DATE_OF_BIRTH' using errcode='22023'; end if;
  if nullif(p_payload->>'position','') is null then raise exception 'POSITION_REQUIRED' using errcode='22023'; end if;
  v_position:=(p_payload->>'position')::public.player_position;
  if nullif(p_payload->>'preferred_foot','') is not null then v_foot:=(p_payload->>'preferred_foot')::public.preferred_foot; end if;
  v_jersey:=nullif(p_payload->>'jersey_number','')::integer;
  v_height:=nullif(p_payload->>'height_cm','')::integer;
  v_weight:=nullif(p_payload->>'weight_kg','')::integer;
  if v_doc_type in ('mykad','mykid') and v_doc_number is not null
     and char_length(regexp_replace(v_doc_number,'[^0-9]','','g'))<>12 then
    raise exception 'INVALID_MYKAD_NUMBER' using errcode='22023';
  end if;
  select * into v_existing from public.players p where p.profile_id=v_uid order by p.created_at limit 1 for update;
  if v_existing.id is not null then
    if v_existing.kyc_status='verified'
      and (v_existing.date_of_birth is distinct from v_dob
        or (v_doc_type in ('mykad','mykid') and v_doc_number is not null and v_existing.ic_number is distinct from v_doc_number)) then
      raise exception 'VERIFIED_IDENTITY_LOCKED' using errcode='42501';
    end if;
    update public.players set
      full_name=case when v_existing.kyc_status='verified' then full_name else v_name end,
      preferred_name=v_preferred_name,
      date_of_birth=case when v_existing.kyc_status='verified' then date_of_birth else v_dob end,
      position=v_position,preferred_foot=coalesce(v_foot,preferred_foot),
      jersey_number=coalesce(v_jersey,jersey_number),height_cm=coalesce(v_height,height_cm),
      weight_kg=coalesce(v_weight,weight_kg),phone=coalesce(v_phone,phone),
      ic_number=case when v_existing.kyc_status='verified' then ic_number
        when v_doc_type in ('mykad','mykid') then coalesce(v_doc_number,ic_number) else ic_number end,
      updated_at=now()
    where id=v_existing.id returning id into v_id;
  else
    insert into public.players(profile_id,full_name,preferred_name,date_of_birth,position,preferred_foot,
      jersey_number,height_cm,weight_kg,phone,ic_number,is_active,kyc_status,passport_frame)
    values(v_uid,v_name,v_preferred_name,v_dob,v_position,v_foot,v_jersey,v_height,v_weight,v_phone,
      case when v_doc_type in ('mykad','mykid') then v_doc_number else null end,true,'unverified','unverified')
    returning id into v_id;
  end if;
  if v_doc_type='passport' and v_doc_number is not null
     and coalesce(v_existing.kyc_status,'unverified')<>'verified' then
    update public.profiles set passport_number=v_doc_number,updated_at=now() where id=v_uid;
  end if;
  return jsonb_build_object('ok',true,'success',true,'reason','PLAYER_PROFILE_SAVED','player_id',v_id,'id',v_id);
end;
$function$;

create or replace function public.submit_player_kyc(p_player_id uuid,p_ic_number text,p_document_url text)
returns jsonb language plpgsql security definer set search_path=''
as $function$
declare
  v_role public.user_role:=(select public.get_my_role());
  v_player record;
  v_clean_ic text;
begin
  if auth.uid() is null then raise exception 'AUTH_REQUIRED' using errcode='42501'; end if;
  select p.id,p.profile_id,p.club_id,p.kyc_status into v_player from public.players p where p.id=p_player_id for update;
  if not found then return jsonb_build_object('ok',false,'error','Pemain tidak dijumpai'); end if;
  if v_player.kyc_status='verified' then return jsonb_build_object('ok',false,'error','KYC sudah disahkan'); end if;
  if not (v_role='developer'::public.user_role or v_player.profile_id=auth.uid()
    or (v_role='club_admin'::public.user_role and public.is_club_admin(v_player.club_id))
    or (v_role='coach'::public.user_role and exists(select 1 from public.coaches co
      where co.profile_id=auth.uid() and co.club_id=v_player.club_id and co.is_active=true))) then
    raise exception 'PLAYER_KYC_SCOPE_DENIED' using errcode='42501';
  end if;
  v_clean_ic:=regexp_replace(coalesce(p_ic_number,''),'[^0-9]','','g');
  if char_length(v_clean_ic)<>12 then return jsonb_build_object('ok',false,'error','Nombor IC tidak sah — mesti 12 digit'); end if;
  if p_document_url is not null and not exists(select 1 from storage.objects o
    where o.bucket_id='player-ic-documents' and o.name=p_document_url
      and (o.owner=auth.uid() or o.owner_id=auth.uid()::text)) then
    raise exception 'KYC_DOCUMENT_NOT_OWNED' using errcode='42501';
  end if;
  update public.players set ic_number=p_ic_number,ic_document_url=p_document_url,
    kyc_status='submitted',kyc_submitted_at=now(),kyc_reject_reason=null,updated_at=now()
  where id=p_player_id;
  return jsonb_build_object('ok',true,'player_id',p_player_id,'message','Dokumen IC dihantar untuk semakan.');
end;
$function$;

drop policy if exists ic_documents_owner_or_reviewer_read on storage.objects;
create policy ic_documents_owner_or_reviewer_read on storage.objects for select to authenticated
using(bucket_id='player-ic-documents' and (
  owner=auth.uid() or owner_id=auth.uid()::text
  or (select public.get_my_role()) in ('developer'::public.user_role,'technical_assessor'::public.user_role)
));
drop policy if exists payment_receipts_owner_or_developer_read on storage.objects;
create policy payment_receipts_owner_or_developer_read on storage.objects for select to authenticated
using(bucket_id='payment-receipts' and (
  owner=auth.uid() or owner_id=auth.uid()::text
  or (select public.get_my_role())='developer'::public.user_role
));

commit;
