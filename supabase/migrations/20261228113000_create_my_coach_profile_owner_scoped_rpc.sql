-- Owner-scoped creation of a dormant operational Coach row.
-- This does not activate a Coach, assign a club, set paid/approval state,
-- or grant any club capability. profiles.role is used only as the existing
-- Coach-persona eligibility check for creating the user's own dormant row.
begin;

-- The legacy standalone unique index (if present) is in public with the table.
set local search_path = public, pg_temp;

do $migration$
declare
  v_profile_attnum smallint;
  v_existing_unique_index text;
begin
  if exists (
    select 1
    from public.coaches
    where profile_id is not null
    group by profile_id
    having count(*) > 1
  ) then
    raise exception 'COACH_PROFILE_ID_DUPLICATES: reconcile duplicate owners before adding uniqueness';
  end if;

  select a.attnum
    into strict v_profile_attnum
  from pg_catalog.pg_attribute a
  where a.attrelid = 'public.coaches'::regclass
    and a.attname = 'profile_id'
    and not a.attisdropped;

  if not exists (
    select 1
    from pg_catalog.pg_constraint c
    where c.conrelid = 'public.coaches'::regclass
      and c.contype = 'u'
      and pg_catalog.cardinality(c.conkey) = 1
      and c.conkey[1] = v_profile_attnum
  ) then
    -- A legacy migration may already have created the equivalent standalone
    -- unique index. Attach it as a named constraint instead of duplicating it.
    select idx.relname
      into v_existing_unique_index
    from pg_catalog.pg_index i
    join pg_catalog.pg_class idx on idx.oid = i.indexrelid
    join pg_catalog.pg_namespace n on n.oid = idx.relnamespace
    where i.indrelid = 'public.coaches'::regclass
      and i.indisunique
      and i.indisvalid
      and i.indpred is null
      and i.indexprs is null
      and i.indnkeyatts = 1
      and i.indnatts = 1
      and i.indkey[0] = v_profile_attnum
      and not exists (
        select 1 from pg_catalog.pg_constraint c
        where c.conindid = i.indexrelid
      )
    limit 1;

    if v_existing_unique_index is not null then
      execute pg_catalog.format(
        'alter table public.coaches add constraint coaches_profile_id_unique unique using index %I',
        v_existing_unique_index
      );
    else
      alter table public.coaches
        add constraint coaches_profile_id_unique unique (profile_id);
    end if;
  end if;
end;
$migration$;

create or replace function public.create_my_coach_profile()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_profile_id uuid := auth.uid();
  v_full_name text;
  v_coach_id uuid;
  v_created boolean := false;
begin
  if v_profile_id is null then
    raise exception 'AUTH_REQUIRED' using errcode = '42501';
  end if;

  -- The only identity accepted is the JWT subject. No profile_id or club_id
  -- is accepted from the browser. The role check only permits the user's own
  -- existing Coach persona to create a dormant record; it grants no access.
  select nullif(pg_catalog.btrim(p.full_name), '')
    into v_full_name
  from public.profiles p
  where p.id = v_profile_id
    and p.role = 'coach'::public.user_role
    and p.is_active is true;

  if not found then
    raise exception 'ACTIVE_COACH_PROFILE_REQUIRED' using errcode = '42501';
  end if;

  if v_full_name is null then
    raise exception 'COACH_PROFILE_NAME_REQUIRED' using errcode = '22023';
  end if;

  -- Deliberately override unsafe table defaults: no club, no active status,
  -- and no KYC/passport verification. No payment or accreditation is assigned.
  insert into public.coaches (
    profile_id,
    full_name,
    club_id,
    is_active,
    kyc_status,
    passport_frame
  ) values (
    v_profile_id,
    v_full_name,
    null,
    false,
    'unverified',
    'unverified'
  )
  on conflict (profile_id) do nothing
  returning id into v_coach_id;

  if found then
    v_created := true;
  else
    select c.id
      into v_coach_id
    from public.coaches c
    where c.profile_id = v_profile_id;
  end if;

  if v_coach_id is null then
    raise exception 'COACH_PROFILE_CREATE_FAILED' using errcode = 'P0001';
  end if;

  return pg_catalog.jsonb_build_object(
    'success', true,
    'created', v_created,
    'coach_id', v_coach_id
  );
end;
$function$;

revoke all on function public.create_my_coach_profile() from public, anon, authenticated;
grant execute on function public.create_my_coach_profile() to authenticated;

comment on function public.create_my_coach_profile() is
  'Creates at most one dormant Coach row for auth.uid(); never accepts a target profile or club and never grants active club access.';

notify pgrst, 'reload schema';
commit;
