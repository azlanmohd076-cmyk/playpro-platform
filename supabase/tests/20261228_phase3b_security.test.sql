-- PlayPro Fasa 3B security and Option C contract checks.
-- Run after migrations 20261228000100 through 20261228000400 on a disposable DB.
-- This suite reads only catalog/privilege metadata and does not touch business rows.

DO $test$
DECLARE
  v_count integer;
  v_bad text;
BEGIN
  -- The only anonymous view SELECT grants must match the six approved public views.
  SELECT COUNT(*) INTO v_count
  FROM pg_class c
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public'
    AND c.relkind='v'
    AND has_table_privilege('anon',c.oid,'SELECT');

  IF v_count <> 6 THEN
    RAISE EXCEPTION 'Expected exactly 6 anonymous public view grants; found %',v_count;
  END IF;

  SELECT string_agg(c.relname,', ' ORDER BY c.relname) INTO v_bad
  FROM pg_class c
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public'
    AND c.relkind='v'
    AND has_table_privilege('anon',c.oid,'SELECT')
    AND c.relname NOT IN (
      'v_standings','v_top_scorers','v_profiles_public',
      'v_seasons','v_venues','v_active_suspensions'
    );

  IF v_bad IS NOT NULL THEN
    RAISE EXCEPTION 'Unapproved anonymous view grants remain: %',v_bad;
  END IF;

  -- The public suspension view keeps its existing column contract but must
  -- redact internal disciplinary notes for direct anonymous view readers.
  IF position('NULL::text' IN pg_get_viewdef('public.v_active_suspensions'::regclass,true)) = 0 THEN
    RAISE EXCEPTION 'v_active_suspensions does not redact internal reason_notes';
  END IF;

  IF has_table_privilege('anon','public.players','SELECT') THEN
    RAISE EXCEPTION 'anon can still SELECT public.players';
  END IF;

  IF has_table_privilege('anon','public.match_events','SELECT')
     OR has_table_privilege('anon','public.match_results','SELECT')
     OR has_table_privilege('anon','public.player_match_stats','SELECT')
     OR has_table_privilege('anon','public.standings','SELECT') THEN
    RAISE EXCEPTION 'anon can still read one or more match/statistics base tables';
  END IF;

  IF has_table_privilege('authenticated','public.match_events','INSERT')
     OR has_table_privilege('authenticated','public.match_events','UPDATE')
     OR has_table_privilege('authenticated','public.match_events','DELETE')
     OR has_table_privilege('authenticated','public.match_results','INSERT')
     OR has_table_privilege('authenticated','public.match_results','UPDATE')
     OR has_table_privilege('authenticated','public.match_results','DELETE')
     OR has_table_privilege('authenticated','public.player_match_stats','INSERT')
     OR has_table_privilege('authenticated','public.player_match_stats','UPDATE')
     OR has_table_privilege('authenticated','public.player_match_stats','DELETE')
     OR has_table_privilege('authenticated','public.standings','INSERT')
     OR has_table_privilege('authenticated','public.standings','UPDATE')
     OR has_table_privilege('authenticated','public.standings','DELETE')
     OR has_table_privilege('authenticated','public.match_events','TRUNCATE')
     OR has_table_privilege('authenticated','public.match_results','TRUNCATE')
     OR has_table_privilege('authenticated','public.player_match_stats','TRUNCATE')
     OR has_table_privilege('authenticated','public.standings','TRUNCATE')
     OR has_table_privilege('authenticated','public.match_events','REFERENCES')
     OR has_table_privilege('authenticated','public.match_events','TRIGGER') THEN
    RAISE EXCEPTION 'authenticated retains a direct write/DDL privilege on Option C ledger/derived tables';
  END IF;

  IF has_table_privilege('anon','public.match_admin_assignments','SELECT')
     OR has_table_privilege('authenticated','public.match_admin_assignments','INSERT')
     OR has_table_privilege('authenticated','public.match_admin_assignments','UPDATE')
     OR has_table_privilege('authenticated','public.match_admin_assignments','DELETE')
     OR has_table_privilege('authenticated','public.match_admin_assignments','TRUNCATE') THEN
    RAISE EXCEPTION 'Match Observer assignments are not RPC-owned';
  END IF;

  SELECT COUNT(*) INTO v_count
  FROM pg_class c
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public'
    AND c.relkind IN ('r','p')
    AND has_table_privilege('anon',c.oid,'SELECT');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'anon can still SELECT from % public base tables',v_count;
  END IF;

  SELECT COUNT(*) INTO v_count
  FROM pg_class c
  JOIN pg_namespace n ON n.oid=c.relnamespace
  WHERE n.nspname='public'
    AND c.relkind='m'
    AND has_table_privilege('anon',c.oid,'SELECT');
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'anon can still SELECT from % public materialized views',v_count;
  END IF;

  -- Only these narrowly-scoped, read-only public RPCs may be executed by anon.
  SELECT COUNT(*) INTO v_count
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public'
    AND p.prosecdef
    AND has_function_privilege('anon',p.oid,'EXECUTE');

  IF v_count <> 4 THEN
    RAISE EXCEPTION 'Expected exactly 4 anonymous SECURITY DEFINER read RPCs; found %',v_count;
  END IF;

  IF has_function_privilege('anon','public.start_match(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.record_match_event(uuid,public.match_event_type,uuid,uuid,uuid,smallint,smallint,smallint,text)','EXECUTE')
     OR has_function_privilege('anon','public.end_match(uuid,smallint,smallint)','EXECUTE')
     OR has_function_privilege('anon','public.finalize_match(uuid)','EXECUTE')
     OR has_function_privilege('anon','public.void_match_event(uuid,text)','EXECUTE')
     OR has_function_privilege('anon','public.request_match_result_correction(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'anon can execute an administrative or match-writing RPC';
  END IF;

  IF has_function_privilege('anon','public.assign_match_observers(uuid,uuid,uuid,uuid)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.assign_match_observers(uuid,uuid,uuid,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Observer assignment RPC must be authenticated-admin only';
  END IF;

  IF NOT has_function_privilege('authenticated','public.start_match(uuid)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.record_match_event(uuid,public.match_event_type,uuid,uuid,uuid,smallint,smallint,smallint,text)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.end_match(uuid,smallint,smallint)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.finalize_match(uuid)','EXECUTE')
     OR NOT has_function_privilege('authenticated','public.request_match_result_correction(uuid,text)','EXECUTE') THEN
    RAISE EXCEPTION 'authenticated is missing one or more approved Match Observer RPC grants';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public'
      AND p.proname='start_match'
      AND p.prosecdef
      AND 'search_path=""'=ANY(p.proconfig)
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public'
      AND p.proname='record_match_event'
      AND p.prosecdef
      AND 'search_path=""'=ANY(p.proconfig)
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_proc p
    JOIN pg_namespace n ON n.oid=p.pronamespace
    WHERE n.nspname='public'
      AND p.proname='finalize_match'
      AND p.prosecdef
      AND 'search_path=""'=ANY(p.proconfig)
  ) THEN
    RAISE EXCEPTION 'One or more new Match Observer SECURITY DEFINER functions do not pin search_path to empty';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='match_events'
      AND t.tgname='trg_match_events_assign_sequence'
      AND NOT t.tgisinternal
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='match_results'
      AND t.tgname='trg_match_results_recalculate_standings'
      AND NOT t.tgisinternal
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_trigger t
    JOIN pg_class c ON c.oid=t.tgrelid
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relname='fixtures'
      AND t.tgname='trg_guard_fixture_status_transition'
      AND NOT t.tgisinternal
  ) THEN
    RAISE EXCEPTION 'One or more required Option C triggers are missing';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_class c
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public'
      AND c.relname='match_result_correction_log'
      AND c.relkind='r'
  ) OR NOT EXISTS (
    SELECT 1 FROM pg_class c
    JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public'
      AND c.relname='match_admin_assignments'
      AND c.relkind='r'
  ) THEN
    RAISE EXCEPTION 'Observer assignment or official-result correction audit table is missing';
  END IF;

  IF has_table_privilege('anon','public.match_result_correction_log','SELECT')
     OR has_table_privilege('authenticated','public.match_result_correction_log','SELECT') THEN
    RAISE EXCEPTION 'Correction log must remain RPC-owned and not directly readable';
  END IF;
END;
$test$;
