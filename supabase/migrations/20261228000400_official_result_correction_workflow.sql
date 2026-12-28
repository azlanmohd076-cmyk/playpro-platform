-- PlayPro Fasa 3B — audited official-result correction and re-ratification.
-- An official result is never edited in place. An authorized main referee or
-- league manager opens a correction case, the fixture returns to in-progress,
-- event edits use the normal Option C correction RPC, and the main referee
-- re-ratifies the newly-derived report.

BEGIN;

CREATE TABLE IF NOT EXISTS public.match_result_correction_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fixture_id uuid NOT NULL REFERENCES public.fixtures(id) ON DELETE RESTRICT,
  match_result_id uuid NOT NULL REFERENCES public.match_results(id) ON DELETE RESTRICT,
  requested_by uuid NOT NULL REFERENCES public.profiles(id) ON DELETE RESTRICT,
  reason text NOT NULL CHECK (length(trim(reason)) >= 15),
  previous_home_goals integer NOT NULL,
  previous_away_goals integer NOT NULL,
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open','approved','rejected')),
  requested_at timestamptz NOT NULL DEFAULT now(),
  approved_by uuid REFERENCES public.profiles(id) ON DELETE RESTRICT,
  approved_at timestamptz,
  approved_home_goals integer,
  approved_away_goals integer
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_match_result_correction_open
  ON public.match_result_correction_log(fixture_id)
  WHERE status = 'open';

CREATE INDEX IF NOT EXISTS idx_match_result_correction_fixture
  ON public.match_result_correction_log(fixture_id,requested_at DESC);

ALTER TABLE public.match_result_correction_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.match_result_correction_log FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.request_match_result_correction(
  p_fixture_id uuid,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_result public.match_results%ROWTYPE;
  v_correction_id uuid;
  v_authorized boolean;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF NULLIF(trim(p_reason),'') IS NULL OR length(trim(p_reason)) < 15 THEN
    RAISE EXCEPTION 'Correction reason must contain at least 15 characters'
      USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_fixture
  FROM public.fixtures AS f
  WHERE f.id = p_fixture_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  SELECT * INTO v_result
  FROM public.match_results AS mr
  WHERE mr.fixture_id = p_fixture_id
  FOR UPDATE;

  IF NOT FOUND OR v_fixture.status <> 'official'::public.fixture_status OR NOT v_result.is_official THEN
    RAISE EXCEPTION 'Only an official match result can enter the correction workflow';
  END IF;

  v_authorized := public.match_is_admin_for_fixture(p_fixture_id)
    OR EXISTS (
      SELECT 1
      FROM public.referee_assignments AS ra
      JOIN public.referees AS r ON r.id = ra.referee_id
      JOIN public.profiles AS p ON p.id = r.profile_id
      WHERE ra.fixture_id = p_fixture_id
        AND ra.role = 'main_referee'::public.fixture_official_role
        AND r.profile_id = v_uid
        AND r.is_active = true
        AND p.is_active = true
        AND p.is_active = true
      AND p.role = 'referee'::public.user_role
    );

  IF NOT v_authorized THEN
    RAISE EXCEPTION 'Only the appointed main referee or league manager may reopen an official result'
      USING ERRCODE = '42501';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.match_result_correction_log AS cr
    WHERE cr.fixture_id = p_fixture_id AND cr.status = 'open'
  ) THEN
    RAISE EXCEPTION 'An open correction case already exists for this fixture';
  END IF;

  INSERT INTO public.match_result_correction_log (
    fixture_id,match_result_id,requested_by,reason,previous_home_goals,previous_away_goals
  )
  VALUES (
    p_fixture_id,v_result.id,v_uid,left(trim(p_reason),1000),
    v_result.home_goals,v_result.away_goals
  )
  RETURNING id INTO v_correction_id;

  -- The existing official-result trigger has been replaced by a full, idempotent
  -- standings recalculation. Demotion removes the old official result atomically.
  UPDATE public.match_results
  SET is_official = false,
      ratified_by = NULL,
      ratified_at = NULL,
      updated_at = now()
  WHERE id = v_result.id;

  -- Reopen the same event ledger for reasoned correction and subsequent re-end.
  -- The start marker remains, so the fixture status guard validates this transition.
  UPDATE public.fixtures
  SET status = 'in_progress'::public.fixture_status,
      updated_at = now()
  WHERE id = p_fixture_id;

  RETURN jsonb_build_object(
    'ok',true,
    'fixture_id',p_fixture_id,
    'correction_id',v_correction_id,
    'status','in_progress',
    'previous_home_goals',v_result.home_goals,
    'previous_away_goals',v_result.away_goals
  );
END;
$function$;

-- Re-derive once more from the ledger immediately before ratification. The same
-- procedure is idempotent and avoids relying on a stale provisional match_results row.
CREATE OR REPLACE FUNCTION public.finalize_match(p_fixture_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_result public.match_results%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles AS active_profile
    WHERE active_profile.id = v_uid
      AND active_profile.is_active = true
  ) THEN
    RAISE EXCEPTION 'An active PlayPro profile is required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_fixture
  FROM public.fixtures AS f
  WHERE f.id = p_fixture_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    JOIN public.profiles AS p ON p.id = r.profile_id
    WHERE ra.fixture_id = p_fixture_id
      AND ra.role = 'main_referee'::public.fixture_official_role
      AND r.profile_id = v_uid
      AND r.is_active = true
      AND p.is_active = true
      AND p.role = 'referee'::public.user_role
  ) THEN
    RAISE EXCEPTION 'Only the appointed active main referee may approve the Match Report'
      USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_result
  FROM public.match_results AS mr
  WHERE mr.fixture_id = p_fixture_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Derived Match Report is missing; result not approved';
  END IF;

  IF v_result.is_official THEN
    RETURN jsonb_build_object(
      'ok',true,'fixture_id',p_fixture_id,'already_official',true,
      'home_goals',v_result.home_goals,'away_goals',v_result.away_goals
    );
  END IF;

  IF v_fixture.status <> 'completed'::public.fixture_status
     OR NOT EXISTS (
       SELECT 1 FROM public.match_events AS me
       WHERE me.fixture_id = p_fixture_id
         AND me.event_type = 'match_end'::public.match_event_type
         AND me.is_cancelled = false
     ) THEN
    RAISE EXCEPTION 'Match Report must be ended and generated before referee approval';
  END IF;

  PERFORM public.recalculate_match_result(p_fixture_id);

  SELECT * INTO v_result
  FROM public.match_results AS mr
  WHERE mr.fixture_id = p_fixture_id
  FOR UPDATE;

  UPDATE public.match_results
  SET is_official = true,
      ratified_by = v_uid,
      ratified_at = now(),
      entered_by = COALESCE(entered_by,v_uid),
      updated_at = now()
  WHERE fixture_id = p_fixture_id
    AND is_official = false;

  UPDATE public.fixtures
  SET status = 'official'::public.fixture_status,
      updated_at = now()
  WHERE id = p_fixture_id;

  UPDATE public.match_result_correction_log
  SET status = 'approved',
      approved_by = v_uid,
      approved_at = now(),
      approved_home_goals = v_result.home_goals,
      approved_away_goals = v_result.away_goals
  WHERE fixture_id = p_fixture_id
    AND status = 'open';

  RETURN jsonb_build_object(
    'ok',true,'fixture_id',p_fixture_id,'official',true,
    'home_goals',v_result.home_goals,'away_goals',v_result.away_goals
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.request_match_result_correction(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.request_match_result_correction(uuid,text) TO authenticated;

REVOKE ALL ON FUNCTION public.finalize_match(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.finalize_match(uuid) TO authenticated;

COMMIT;
