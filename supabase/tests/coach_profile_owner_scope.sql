-- Owner-scope and ACL regression test for create_my_coach_profile().
-- Run only in a disposable Supabase development database with at least two
-- active profiles.role='coach' profiles that do not yet have coaches rows.
-- The test creates temporary rows inside one transaction and rolls it back.

begin;

do $owner_scope_test$
declare
  v_owner_profile_id uuid;
  v_attacker_profile_id uuid;
  v_result jsonb;
  v_coach_id uuid;
  v_row_count integer;
  v_club_id uuid;
  v_is_active boolean;
  v_kyc_status text;
  v_passport_frame text;
begin
  select p.id
    into v_owner_profile_id
  from public.profiles p
  where p.role = 'coach'::public.user_role
    and p.is_active is true
    and nullif(pg_catalog.btrim(p.full_name), '') is not null
    and not exists (
      select 1 from public.coaches c where c.profile_id = p.id
    )
  order by p.created_at, p.id
  limit 1;

  if v_owner_profile_id is null then
    raise exception 'TEST_FIXTURE_REQUIRED: add an active Coach profile without a coaches row in the disposable database';
  end if;

  select p.id
    into v_attacker_profile_id
  from public.profiles p
  where p.id <> v_owner_profile_id
    and p.role = 'coach'::public.user_role
    and p.is_active is true
    and nullif(pg_catalog.btrim(p.full_name), '') is not null
    and not exists (
      select 1 from public.coaches c where c.profile_id = p.id
    )
  order by p.created_at, p.id
  limit 1;

  if v_attacker_profile_id is null then
    raise exception 'TEST_FIXTURE_REQUIRED: add a second active Coach profile without a coaches row in the disposable database';
  end if;

  perform pg_catalog.set_config('request.jwt.claim.sub', v_owner_profile_id::text, true);
  perform pg_catalog.set_config('playpro.test.coach_owner_profile_id', v_owner_profile_id::text, true);

  v_result := public.create_my_coach_profile();
  if (v_result ->> 'success') is distinct from 'true'
     or (v_result ->> 'created') is distinct from 'true' then
    raise exception 'OWNER_SCOPE_TEST_FAILED: valid Coach could not create own row: %', v_result;
  end if;

  v_coach_id := (v_result ->> 'coach_id')::uuid;
  select count(*) into v_row_count
  from public.coaches c
  where c.profile_id = v_owner_profile_id;

  if v_row_count <> 1 then
    raise exception 'OWNER_SCOPE_TEST_FAILED: expected exactly one owner row, got %', v_row_count;
  end if;

  select c.club_id, c.is_active, c.kyc_status, c.passport_frame
    into v_club_id, v_is_active, v_kyc_status, v_passport_frame
  from public.coaches c
  where c.id = v_coach_id;

  if v_club_id is not null
     or v_is_active is distinct from false
     or v_kyc_status is distinct from 'unverified'
     or v_passport_frame is distinct from 'unverified' then
    raise exception 'OWNER_SCOPE_TEST_FAILED: created row has unsafe club/active/verification state';
  end if;

  v_result := public.create_my_coach_profile();
  if (v_result ->> 'created') is distinct from 'false'
     or (v_result ->> 'coach_id')::uuid is distinct from v_coach_id then
    raise exception 'OWNER_SCOPE_TEST_FAILED: repeated request was not idempotent: %', v_result;
  end if;

  -- A second Coach identity may create only its own row; the zero-argument
  -- RPC must never accept a target profile or change the first Coach's row.
  perform pg_catalog.set_config('request.jwt.claim.sub', v_attacker_profile_id::text, true);
  v_result := public.create_my_coach_profile();
  if (v_result ->> 'success') is distinct from 'true'
     or (v_result ->> 'created') is distinct from 'true' then
    raise exception 'OWNER_SCOPE_TEST_FAILED: second Coach could not create its own row: %', v_result;
  end if;

  if not exists (
    select 1 from public.coaches c where c.profile_id = v_attacker_profile_id
  ) then
    raise exception 'OWNER_SCOPE_TEST_FAILED: second Coach row was not self-owned';
  end if;

  select count(*) into v_row_count
  from public.coaches c
  where c.profile_id = v_owner_profile_id;
  if v_row_count <> 1 then
    raise exception 'OWNER_SCOPE_TEST_FAILED: second Coach changed the first Coach owner row';
  end if;

  if pg_catalog.to_regprocedure('public.create_my_coach_profile(uuid)') is not null then
    raise exception 'OWNER_SCOPE_TEST_FAILED: target-profile overload must not exist';
  end if;

  if has_table_privilege('authenticated', 'public.coaches', 'INSERT')
     or has_table_privilege('authenticated', 'public.coaches', 'UPDATE')
     or has_any_column_privilege('authenticated', 'public.coaches', 'INSERT')
     or has_any_column_privilege('authenticated', 'public.coaches', 'UPDATE')
     or has_table_privilege('anon', 'public.coaches', 'INSERT')
     or has_table_privilege('anon', 'public.coaches', 'UPDATE')
     or has_any_column_privilege('anon', 'public.coaches', 'INSERT')
     or has_any_column_privilege('anon', 'public.coaches', 'UPDATE') then
    raise exception 'OWNER_SCOPE_TEST_FAILED: direct table or column write privilege is present';
  end if;

  if not (
    select c.relrowsecurity
    from pg_catalog.pg_class c
    where c.oid = 'public.coaches'::regclass
  ) then
    raise exception 'OWNER_SCOPE_TEST_FAILED: coaches RLS is disabled';
  end if;

  if exists (
    select 1 from pg_catalog.pg_policy p
    where p.polrelid = 'public.coaches'::regclass
      and p.polcmd in ('a', 'w', '*')
  ) then
    raise exception 'OWNER_SCOPE_TEST_FAILED: client-facing INSERT/UPDATE policy is present';
  end if;

  if has_function_privilege('anon', 'public.create_my_coach_profile()', 'EXECUTE')
     or not has_function_privilege('authenticated', 'public.create_my_coach_profile()', 'EXECUTE') then
    raise exception 'OWNER_SCOPE_TEST_FAILED: RPC execute grants are incorrect';
  end if;
end;
$owner_scope_test$;

-- The second Coach identity now attempts direct cross-owner writes. The role
-- change makes PostgreSQL ACL enforcement, rather than UI hiding, the test.
set local role authenticated;

do $direct_dml_test$
declare
  v_owner_profile_id uuid := current_setting('playpro.test.coach_owner_profile_id')::uuid;
begin
  begin
    insert into public.coaches (profile_id, full_name, club_id, is_active)
    values (v_owner_profile_id, 'FORBIDDEN TEST ROW', null, true);
    raise exception 'OWNER_SCOPE_TEST_FAILED: authenticated INSERT unexpectedly succeeded';
  exception
    when insufficient_privilege then
      null;
  end;

  begin
    update public.coaches
       set full_name = 'FORBIDDEN UPDATE'
     where profile_id = v_owner_profile_id;
    raise exception 'OWNER_SCOPE_TEST_FAILED: authenticated UPDATE unexpectedly succeeded';
  exception
    when insufficient_privilege then
      null;
  end;
end;
$direct_dml_test$;

reset role;
rollback;
