-- PlayPro Fasa 3B — Option C backend writer and derived records.
-- Event ledger: match_events. Derived outputs: match_results, player_match_stats, standings.
-- Every RPC authenticates the caller, validates fixture scope and records the actor.
-- This migration intentionally stops the legacy fixture-completion pipeline from
-- rewriting DNA/passport values from the incompatible legacy event vocabulary.

BEGIN;

CREATE OR REPLACE FUNCTION public.match_is_admin_for_fixture(p_fixture_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT
    EXISTS (
      SELECT 1
      FROM public.profiles AS p
      WHERE p.id = (SELECT auth.uid())
        AND p.is_active = true
        AND p.role IN (
          'developer'::public.user_role,
          'league_admin'::public.user_role,
          'league_founder'::public.user_role
        )
    )
    OR EXISTS (
      SELECT 1
      FROM public.fixtures AS f
      JOIN public.league_staff AS ls
        ON ls.league_id = f.league_id
      WHERE f.id = p_fixture_id
        AND ls.profile_id = (SELECT auth.uid())
        AND ls.role = 'league_admin'::public.league_staff_role
    );
$function$;

CREATE OR REPLACE FUNCTION public.can_read_match_events(p_fixture_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT public.match_is_admin_for_fixture(p_fixture_id)
    OR EXISTS (
      SELECT 1
      FROM public.match_admin_assignments AS ma
      JOIN public.profiles AS p ON p.id = ma.profile_id
      WHERE ma.fixture_id = p_fixture_id
        AND ma.profile_id = (SELECT auth.uid())
        AND p.is_active = true
        AND ma.status <> 'revoked'
    )
    OR EXISTS (
      SELECT 1
      FROM public.referee_assignments AS ra
      JOIN public.referees AS r ON r.id = ra.referee_id
      JOIN public.profiles AS p ON p.id = r.profile_id
      WHERE ra.fixture_id = p_fixture_id
        AND r.profile_id = (SELECT auth.uid())
        AND r.is_active = true
        AND p.is_active = true
    );
$function$;

CREATE OR REPLACE FUNCTION public.assign_match_event_sequence()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_next integer;
BEGIN
  PERFORM 1
  FROM public.fixtures AS f
  WHERE f.id = NEW.fixture_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  IF NEW.sequence IS NULL THEN
    SELECT COALESCE(MAX(me.sequence), 0) + 1
    INTO v_next
    FROM public.match_events AS me
    WHERE me.fixture_id = NEW.fixture_id;

    NEW.sequence := v_next;
  END IF;

  NEW.entered_by := COALESCE(NEW.entered_by, (SELECT auth.uid()));
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_match_events_assign_sequence ON public.match_events;
CREATE TRIGGER trg_match_events_assign_sequence
BEFORE INSERT ON public.match_events
FOR EACH ROW
EXECUTE FUNCTION public.assign_match_event_sequence();

CREATE OR REPLACE FUNCTION public.recalculate_match_player_stats(p_fixture_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_end_minute integer;
  v_home_id uuid;
  v_away_id uuid;
  v_home_goals integer;
  v_away_goals integer;
  v_rows integer := 0;
BEGIN
  SELECT f.home_club_id, f.away_club_id
  INTO v_home_id, v_away_id
  FROM public.fixtures AS f
  WHERE f.id = p_fixture_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  SELECT CASE
    WHEN EXISTS (
      SELECT 1 FROM public.match_events AS ended
      WHERE ended.fixture_id = p_fixture_id
        AND ended.event_type = 'match_end'::public.match_event_type
        AND ended.is_cancelled = false
    ) THEN COALESCE((
      SELECT MAX(ended.minute)::integer
      FROM public.match_events AS ended
      WHERE ended.fixture_id = p_fixture_id
        AND ended.event_type = 'match_end'::public.match_event_type
        AND ended.is_cancelled = false
    ),0)
    ELSE COALESCE((
      SELECT MAX(e.minute)::integer
      FROM public.match_events AS e
      WHERE e.fixture_id = p_fixture_id
        AND e.is_cancelled = false
        AND e.event_type NOT IN (
          'match_start'::public.match_event_type,
          'match_end'::public.match_event_type
        )
    ),0)
  END
  INTO v_end_minute;

  SELECT
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_home_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_away_id)
    )::integer,
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_away_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_home_id)
    )::integer
  INTO v_home_goals, v_away_goals
  FROM public.match_events AS me
  WHERE me.fixture_id = p_fixture_id
    AND me.is_cancelled = false;

  WITH lineup AS (
    SELECT
      ml.player_id,
      ml.club_id,
      ml.role,
      ml.position_played::text AS position_played,
      CASE
        WHEN ml.role = 'starter'::public.lineup_role THEN 0
        ELSE COALESCE((
          SELECT MIN(e.minute)::integer
          FROM public.match_events AS e
          WHERE e.fixture_id = p_fixture_id
            AND e.is_cancelled = false
            AND e.event_type = 'substitution_on'::public.match_event_type
            AND e.player_id = ml.player_id
        ), v_end_minute)
      END AS entered_minute,
      COALESCE((
        SELECT MIN(e.minute)::integer
        FROM public.match_events AS e
        WHERE e.fixture_id = p_fixture_id
          AND e.is_cancelled = false
          AND e.event_type = 'substitution_on'::public.match_event_type
          AND e.secondary_player_id = ml.player_id
          AND e.minute >= CASE
            WHEN ml.role = 'starter'::public.lineup_role THEN 0
            ELSE COALESCE((
              SELECT MIN(e2.minute)::integer
              FROM public.match_events AS e2
              WHERE e2.fixture_id = p_fixture_id
                AND e2.is_cancelled = false
                AND e2.event_type = 'substitution_on'::public.match_event_type
                AND e2.player_id = ml.player_id
            ), v_end_minute)
          END
      ), v_end_minute) AS exited_minute
    FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.role IN ('starter'::public.lineup_role,'substitute'::public.lineup_role)
  ),
  event_stats AS (
    SELECT
      l.player_id,
      l.club_id,
      l.role,
      l.position_played,
      CASE
        WHEN l.role = 'not_selected'::public.lineup_role THEN 0
        ELSE GREATEST(0, LEAST(v_end_minute, l.exited_minute) - LEAST(v_end_minute, l.entered_minute))
      END::integer AS minutes_played,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
      )::integer AS goals,
      COUNT(e.id) FILTER (WHERE e.event_type = 'assist'::public.match_event_type)::integer AS assists,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN (
          'shot_on_target'::public.match_event_type,
          'shot_off_target'::public.match_event_type,
          'penalty_scored'::public.match_event_type,
          'penalty_missed'::public.match_event_type
        )
      )::integer AS shots,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('shot_on_target'::public.match_event_type,'penalty_scored'::public.match_event_type)
      )::integer AS shots_on_target,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('yellow_card'::public.match_event_type,'second_yellow'::public.match_event_type)
      )::integer AS yellow_cards,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('red_card'::public.match_event_type,'second_yellow'::public.match_event_type)
      )::integer AS red_cards,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('save'::public.match_event_type,'penalty_saved'::public.match_event_type)
      )::integer AS saves,
      COUNT(e.id) FILTER (WHERE e.event_type = 'pass_successful'::public.match_event_type)::integer AS passes_completed,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('pass_successful'::public.match_event_type,'pass_failed'::public.match_event_type)
      )::integer AS passes_attempted,
      COUNT(e.id) FILTER (WHERE e.event_type = 'tackle_won'::public.match_event_type)::integer AS tackles_won,
      COUNT(e.id) FILTER (
        WHERE e.event_type IN ('tackle_won'::public.match_event_type,'tackle_lost'::public.match_event_type)
      )::integer AS tackles_attempted,
      COUNT(e.id) FILTER (WHERE e.event_type = 'interception'::public.match_event_type)::integer AS interceptions
    FROM lineup AS l
    LEFT JOIN public.match_events AS e
      ON e.fixture_id = p_fixture_id
     AND e.player_id = l.player_id
     AND e.club_id = l.club_id
     AND e.is_cancelled = false
    GROUP BY l.player_id,l.club_id,l.role,l.position_played,l.entered_minute,l.exited_minute
  )
  INSERT INTO public.player_match_stats (
    fixture_id,player_id,club_id,started,minutes_played,goals,assists,
    shots,shots_on_target,yellow_cards,red_cards,saves,clean_sheet,
    passes_attempted,passes_completed,tackles_attempted,tackles_won,
    interceptions,position_played,updated_at
  )
  SELECT
    p_fixture_id,
    es.player_id,
    es.club_id,
    es.role = 'starter'::public.lineup_role,
    LEAST(120, es.minutes_played),
    es.goals,
    es.assists,
    es.shots,
    es.shots_on_target,
    LEAST(2, es.yellow_cards),
    LEAST(1, es.red_cards),
    es.saves,
    CASE
      WHEN es.club_id = v_home_id THEN v_away_goals = 0
      WHEN es.club_id = v_away_id THEN v_home_goals = 0
      ELSE false
    END,
    es.passes_attempted,
    es.passes_completed,
    es.tackles_attempted,
    es.tackles_won,
    es.interceptions,
    es.position_played,
    now()
  FROM event_stats AS es
  ON CONFLICT (fixture_id,player_id) DO UPDATE SET
    club_id = EXCLUDED.club_id,
    started = EXCLUDED.started,
    minutes_played = EXCLUDED.minutes_played,
    goals = EXCLUDED.goals,
    assists = EXCLUDED.assists,
    shots = EXCLUDED.shots,
    shots_on_target = EXCLUDED.shots_on_target,
    yellow_cards = EXCLUDED.yellow_cards,
    red_cards = EXCLUDED.red_cards,
    saves = EXCLUDED.saves,
    clean_sheet = EXCLUDED.clean_sheet,
    passes_attempted = EXCLUDED.passes_attempted,
    passes_completed = EXCLUDED.passes_completed,
    tackles_attempted = EXCLUDED.tackles_attempted,
    tackles_won = EXCLUDED.tackles_won,
    interceptions = EXCLUDED.interceptions,
    position_played = EXCLUDED.position_played,
    updated_at = now();

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END;
$function$;

CREATE OR REPLACE FUNCTION public.recalculate_match_result(p_fixture_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_home_id uuid;
  v_away_id uuid;
  v_result record;
BEGIN
  SELECT f.home_club_id, f.away_club_id
  INTO v_home_id, v_away_id
  FROM public.fixtures AS f
  WHERE f.id = p_fixture_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.match_results AS mr
    WHERE mr.fixture_id = p_fixture_id AND mr.is_official = true
  ) THEN
    RAISE EXCEPTION 'Official result is locked; use the controlled correction workflow'
      USING ERRCODE = '42501';
  END IF;

  SELECT
    COUNT(*) FILTER (
      WHERE (e.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND e.club_id = v_home_id)
         OR (e.event_type = 'own_goal'::public.match_event_type AND e.club_id = v_away_id)
    )::integer AS home_goals,
    COUNT(*) FILTER (
      WHERE (e.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND e.club_id = v_away_id)
         OR (e.event_type = 'own_goal'::public.match_event_type AND e.club_id = v_home_id)
    )::integer AS away_goals,
    COUNT(*) FILTER (
      WHERE e.club_id = v_home_id AND e.event_type IN ('shot_on_target'::public.match_event_type,'shot_off_target'::public.match_event_type)
    )::integer AS home_shots,
    COUNT(*) FILTER (
      WHERE e.club_id = v_away_id AND e.event_type IN ('shot_on_target'::public.match_event_type,'shot_off_target'::public.match_event_type)
    )::integer AS away_shots,
    COUNT(*) FILTER (
      WHERE e.club_id = v_home_id AND e.event_type = 'shot_on_target'::public.match_event_type
    )::integer AS home_shots_on_target,
    COUNT(*) FILTER (
      WHERE e.club_id = v_away_id AND e.event_type = 'shot_on_target'::public.match_event_type
    )::integer AS away_shots_on_target,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type = 'corner'::public.match_event_type)::integer AS home_corners,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type = 'corner'::public.match_event_type)::integer AS away_corners,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type = 'free_kick'::public.match_event_type)::integer AS home_free_kicks,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type = 'free_kick'::public.match_event_type)::integer AS away_free_kicks,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type = 'offside'::public.match_event_type)::integer AS home_offsides,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type = 'offside'::public.match_event_type)::integer AS away_offsides,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type IN ('yellow_card'::public.match_event_type,'second_yellow'::public.match_event_type))::integer AS home_yellow_cards,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type IN ('yellow_card'::public.match_event_type,'second_yellow'::public.match_event_type))::integer AS away_yellow_cards,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type IN ('red_card'::public.match_event_type,'second_yellow'::public.match_event_type))::integer AS home_red_cards,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type IN ('red_card'::public.match_event_type,'second_yellow'::public.match_event_type))::integer AS away_red_cards,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type IN ('save'::public.match_event_type,'penalty_saved'::public.match_event_type))::integer AS home_saves,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type IN ('save'::public.match_event_type,'penalty_saved'::public.match_event_type))::integer AS away_saves,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type = 'penalty_scored'::public.match_event_type)::integer AS home_penalties_scored,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type = 'penalty_scored'::public.match_event_type)::integer AS away_penalties_scored,
    COUNT(*) FILTER (WHERE e.club_id = v_home_id AND e.event_type IN ('penalty_scored'::public.match_event_type,'penalty_missed'::public.match_event_type))::integer AS home_penalties_taken,
    COUNT(*) FILTER (WHERE e.club_id = v_away_id AND e.event_type IN ('penalty_scored'::public.match_event_type,'penalty_missed'::public.match_event_type))::integer AS away_penalties_taken
  INTO v_result
  FROM public.match_events AS e
  WHERE e.fixture_id = p_fixture_id
    AND e.is_cancelled = false;

  UPDATE public.match_results AS mr
  SET
    home_goals = COALESCE(v_result.home_goals,0),
    away_goals = COALESCE(v_result.away_goals,0),
    home_shots = COALESCE(v_result.home_shots,0),
    away_shots = COALESCE(v_result.away_shots,0),
    home_shots_on_target = COALESCE(v_result.home_shots_on_target,0),
    away_shots_on_target = COALESCE(v_result.away_shots_on_target,0),
    home_corners = COALESCE(v_result.home_corners,0),
    away_corners = COALESCE(v_result.away_corners,0),
    home_free_kicks = COALESCE(v_result.home_free_kicks,0),
    away_free_kicks = COALESCE(v_result.away_free_kicks,0),
    home_offsides = COALESCE(v_result.home_offsides,0),
    away_offsides = COALESCE(v_result.away_offsides,0),
    home_yellow_cards = COALESCE(v_result.home_yellow_cards,0),
    away_yellow_cards = COALESCE(v_result.away_yellow_cards,0),
    home_red_cards = COALESCE(v_result.home_red_cards,0),
    away_red_cards = COALESCE(v_result.away_red_cards,0),
    home_saves = COALESCE(v_result.home_saves,0),
    away_saves = COALESCE(v_result.away_saves,0),
    home_penalties_scored = COALESCE(v_result.home_penalties_scored,0),
    away_penalties_scored = COALESCE(v_result.away_penalties_scored,0),
    home_penalties_taken = COALESCE(v_result.home_penalties_taken,0),
    away_penalties_taken = COALESCE(v_result.away_penalties_taken,0),
    updated_at = now()
  WHERE mr.fixture_id = p_fixture_id
    AND mr.is_official = false;

  IF NOT FOUND THEN
    INSERT INTO public.match_results (
      fixture_id,home_goals,away_goals,
      home_shots,away_shots,home_shots_on_target,away_shots_on_target,
      home_corners,away_corners,home_free_kicks,away_free_kicks,
      home_offsides,away_offsides,home_yellow_cards,away_yellow_cards,
      home_red_cards,away_red_cards,home_saves,away_saves,
      home_penalties_scored,away_penalties_scored,home_penalties_taken,away_penalties_taken,
      is_official,entered_by
    )
    SELECT
      p_fixture_id,
      COALESCE(v_result.home_goals,0),COALESCE(v_result.away_goals,0),
      COALESCE(v_result.home_shots,0),COALESCE(v_result.away_shots,0),
      COALESCE(v_result.home_shots_on_target,0),COALESCE(v_result.away_shots_on_target,0),
      COALESCE(v_result.home_corners,0),COALESCE(v_result.away_corners,0),
      COALESCE(v_result.home_free_kicks,0),COALESCE(v_result.away_free_kicks,0),
      COALESCE(v_result.home_offsides,0),COALESCE(v_result.away_offsides,0),
      COALESCE(v_result.home_yellow_cards,0),COALESCE(v_result.away_yellow_cards,0),
      COALESCE(v_result.home_red_cards,0),COALESCE(v_result.away_red_cards,0),
      COALESCE(v_result.home_saves,0),COALESCE(v_result.away_saves,0),
      COALESCE(v_result.home_penalties_scored,0),COALESCE(v_result.away_penalties_scored,0),
      COALESCE(v_result.home_penalties_taken,0),COALESCE(v_result.away_penalties_taken,0),
      false,(SELECT auth.uid())
    WHERE NOT EXISTS (
      SELECT 1 FROM public.match_results AS mr WHERE mr.fixture_id = p_fixture_id
    );
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.recalculate_match_standings(
  p_league_id uuid,
  p_season_id uuid
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_rows integer := 0;
BEGIN
  PERFORM pg_advisory_xact_lock(
    hashtextextended(
      'playpro:standings:' || p_league_id::text || ':' || COALESCE(p_season_id::text,'null'),
      0
    )
  );

  WITH participating_clubs AS (
    SELECT f.home_club_id AS club_id
    FROM public.fixtures AS f
    WHERE f.league_id = p_league_id
      AND f.season_id IS NOT DISTINCT FROM p_season_id
    UNION
    SELECT f.away_club_id AS club_id
    FROM public.fixtures AS f
    WHERE f.league_id = p_league_id
      AND f.season_id IS NOT DISTINCT FROM p_season_id
  )
  INSERT INTO public.standings (
    league_id,season_id,club_id,played,wins,draws,losses,
    goals_for,goals_against,goal_difference,points,updated_at
  )
  SELECT p_league_id,p_season_id,pc.club_id,0,0,0,0,0,0,0,0,now()
  FROM participating_clubs AS pc
  WHERE NOT EXISTS (
    SELECT 1 FROM public.standings AS s
    WHERE s.league_id = p_league_id
      AND s.season_id IS NOT DISTINCT FROM p_season_id
      AND s.club_id = pc.club_id
  );

  UPDATE public.standings AS s
  SET played = 0, wins = 0, draws = 0, losses = 0,
      goals_for = 0, goals_against = 0, goal_difference = 0, points = 0,
      updated_at = now()
  WHERE s.league_id = p_league_id
    AND s.season_id IS NOT DISTINCT FROM p_season_id;

  WITH team_results AS (
    SELECT
      f.home_club_id AS club_id,
      1 AS played,
      CASE WHEN mr.home_goals > mr.away_goals THEN 1 ELSE 0 END AS wins,
      CASE WHEN mr.home_goals = mr.away_goals THEN 1 ELSE 0 END AS draws,
      CASE WHEN mr.home_goals < mr.away_goals THEN 1 ELSE 0 END AS losses,
      mr.home_goals AS goals_for,
      mr.away_goals AS goals_against
    FROM public.fixtures AS f
    JOIN public.match_results AS mr ON mr.fixture_id = f.id
    WHERE f.league_id = p_league_id
      AND f.season_id IS NOT DISTINCT FROM p_season_id
      AND mr.is_official = true

    UNION ALL

    SELECT
      f.away_club_id AS club_id,
      1 AS played,
      CASE WHEN mr.away_goals > mr.home_goals THEN 1 ELSE 0 END AS wins,
      CASE WHEN mr.away_goals = mr.home_goals THEN 1 ELSE 0 END AS draws,
      CASE WHEN mr.away_goals < mr.home_goals THEN 1 ELSE 0 END AS losses,
      mr.away_goals AS goals_for,
      mr.home_goals AS goals_against
    FROM public.fixtures AS f
    JOIN public.match_results AS mr ON mr.fixture_id = f.id
    WHERE f.league_id = p_league_id
      AND f.season_id IS NOT DISTINCT FROM p_season_id
      AND mr.is_official = true
  ),
  aggregates AS (
    SELECT
      tr.club_id,
      SUM(tr.played)::integer AS played,
      SUM(tr.wins)::integer AS wins,
      SUM(tr.draws)::integer AS draws,
      SUM(tr.losses)::integer AS losses,
      SUM(tr.goals_for)::integer AS goals_for,
      SUM(tr.goals_against)::integer AS goals_against,
      (SUM(tr.goals_for) - SUM(tr.goals_against))::integer AS goal_difference,
      (SUM(tr.wins) * 3 + SUM(tr.draws))::integer AS points
    FROM team_results AS tr
    GROUP BY tr.club_id
  )
  UPDATE public.standings AS s
  SET played = a.played,
      wins = a.wins,
      draws = a.draws,
      losses = a.losses,
      goals_for = a.goals_for,
      goals_against = a.goals_against,
      goal_difference = a.goal_difference,
      points = a.points,
      updated_at = now()
  FROM aggregates AS a
  WHERE s.league_id = p_league_id
    AND s.season_id IS NOT DISTINCT FROM p_season_id
    AND s.club_id = a.club_id;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_recalculate_official_standings()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_fixture_id uuid;
  v_league_id uuid;
  v_season_id uuid;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_fixture_id := OLD.fixture_id;
  ELSE
    v_fixture_id := NEW.fixture_id;
  END IF;

  SELECT f.league_id,f.season_id
  INTO v_league_id,v_season_id
  FROM public.fixtures AS f
  WHERE f.id = v_fixture_id;

  IF v_league_id IS NOT NULL THEN
    PERFORM public.recalculate_match_standings(v_league_id,v_season_id);
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_recalculate_player_match_stats()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_fixture_id uuid;
  v_status public.fixture_status;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_fixture_id := OLD.fixture_id;
  ELSE
    v_fixture_id := NEW.fixture_id;
  END IF;

  SELECT f.status INTO v_status
  FROM public.fixtures AS f
  WHERE f.id = v_fixture_id;

  IF v_status IS NOT NULL AND v_status <> 'official'::public.fixture_status THEN
    PERFORM public.recalculate_match_player_stats(v_fixture_id);
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.assign_match_observers(
  p_fixture_id uuid,
  p_home_observer_id uuid,
  p_away_observer_id uuid,
  p_start_operator_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_home_assignment uuid;
  v_away_assignment uuid;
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

  IF NOT public.match_is_admin_for_fixture(p_fixture_id) THEN
    RAISE EXCEPTION 'Only the league manager or developer may assign Match Observers'
      USING ERRCODE = '42501';
  END IF;

  IF v_fixture.status <> 'scheduled'::public.fixture_status THEN
    RAISE EXCEPTION 'Observers can only be appointed before the match starts';
  END IF;

  IF p_home_observer_id IS NULL
     OR p_away_observer_id IS NULL
     OR p_home_observer_id = p_away_observer_id
     OR p_start_operator_id IS NULL
     OR p_start_operator_id NOT IN (p_home_observer_id,p_away_observer_id) THEN
    RAISE EXCEPTION 'Two distinct observers are required, with one appointed as start/end operator'
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.profiles AS p
    WHERE p.id = p_home_observer_id AND p.is_active = true
  ) OR NOT EXISTS (
    SELECT 1 FROM public.profiles AS p
    WHERE p.id = p_away_observer_id AND p.is_active = true
  ) THEN
    RAISE EXCEPTION 'Both appointed observers must have active PlayPro profiles'
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    WHERE ra.fixture_id = p_fixture_id
      AND r.profile_id IN (p_home_observer_id,p_away_observer_id)
      AND r.is_active = true
  ) THEN
    RAISE EXCEPTION 'A match official cannot also be one of the two team-side observers'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.match_admin_assignments
  SET status = 'revoked',
      updated_at = now()
  WHERE fixture_id = p_fixture_id
    AND status <> 'revoked';

  INSERT INTO public.match_admin_assignments (
    fixture_id,profile_id,scope_club_id,is_start_operator,status,assigned_by,assigned_at
  )
  VALUES (
    p_fixture_id,p_home_observer_id,v_fixture.home_club_id,
    p_start_operator_id=p_home_observer_id,'assigned',v_uid,now()
  )
  ON CONFLICT (fixture_id,profile_id) DO UPDATE SET
    scope_club_id = EXCLUDED.scope_club_id,
    is_start_operator = EXCLUDED.is_start_operator,
    status = 'assigned',
    assigned_by = EXCLUDED.assigned_by,
    assigned_at = now(),
    accepted_at = NULL,
    updated_at = now()
  RETURNING id INTO v_home_assignment;

  INSERT INTO public.match_admin_assignments (
    fixture_id,profile_id,scope_club_id,is_start_operator,status,assigned_by,assigned_at
  )
  VALUES (
    p_fixture_id,p_away_observer_id,v_fixture.away_club_id,
    p_start_operator_id=p_away_observer_id,'assigned',v_uid,now()
  )
  ON CONFLICT (fixture_id,profile_id) DO UPDATE SET
    scope_club_id = EXCLUDED.scope_club_id,
    is_start_operator = EXCLUDED.is_start_operator,
    status = 'assigned',
    assigned_by = EXCLUDED.assigned_by,
    assigned_at = now(),
    accepted_at = NULL,
    updated_at = now()
  RETURNING id INTO v_away_assignment;

  RETURN jsonb_build_object(
    'ok',true,
    'fixture_id',p_fixture_id,
    'home_observer_assignment_id',v_home_assignment,
    'away_observer_assignment_id',v_away_assignment,
    'start_operator_id',p_start_operator_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.assign_match_observers(uuid,uuid,uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.assign_match_observers(uuid,uuid,uuid,uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.start_match(p_fixture_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_observer_count integer;
  v_home_observers integer;
  v_away_observers integer;
  v_operator_count integer;
  v_event_id uuid;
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
    SELECT 1 FROM public.match_admin_assignments AS ma
    WHERE ma.fixture_id = p_fixture_id
      AND ma.profile_id = v_uid
      AND ma.is_start_operator = true
      AND ma.status IN ('assigned','accepted','active')
  ) THEN
    RAISE EXCEPTION 'Only the appointed Match Start Operator can start the match'
      USING ERRCODE = '42501';
  END IF;

  SELECT
    COUNT(*)::integer,
    COUNT(*) FILTER (WHERE ma.scope_club_id = v_fixture.home_club_id)::integer,
    COUNT(*) FILTER (WHERE ma.scope_club_id = v_fixture.away_club_id)::integer,
    COUNT(*) FILTER (WHERE ma.is_start_operator)::integer
  INTO v_observer_count,v_home_observers,v_away_observers,v_operator_count
  FROM public.match_admin_assignments AS ma
  WHERE ma.fixture_id = p_fixture_id
    AND ma.status IN ('assigned','accepted','active');

  IF v_observer_count <> 2 OR v_home_observers <> 1 OR v_away_observers <> 1 OR v_operator_count <> 1 THEN
    RAISE EXCEPTION 'A fixture requires two distinct team-side observers and exactly one start/end operator';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    JOIN public.profiles AS p ON p.id = r.profile_id
    WHERE ra.fixture_id = p_fixture_id
      AND ra.role = 'main_referee'::public.fixture_official_role
      AND r.is_active = true
      AND p.is_active = true
      AND p.role = 'referee'::public.user_role
  ) OR NOT EXISTS (
    SELECT 1 FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    JOIN public.profiles AS p ON p.id = r.profile_id
    WHERE ra.fixture_id = p_fixture_id
      AND ra.role = 'assistant_referee_1'::public.fixture_official_role
      AND r.is_active = true
      AND p.is_active = true
      AND p.role = 'referee'::public.user_role
  ) OR NOT EXISTS (
    SELECT 1 FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    JOIN public.profiles AS p ON p.id = r.profile_id
    WHERE ra.fixture_id = p_fixture_id
      AND ra.role = 'assistant_referee_2'::public.fixture_official_role
      AND r.is_active = true
      AND p.is_active = true
      AND p.role = 'referee'::public.user_role
  ) THEN
    RAISE EXCEPTION 'The appointed main referee and two assistant referees must be active before kick-off';
  END IF;

  IF (
    SELECT COUNT(DISTINCT r.profile_id)
    FROM public.referee_assignments AS ra
    JOIN public.referees AS r ON r.id = ra.referee_id
    JOIN public.profiles AS p ON p.id = r.profile_id
    WHERE ra.fixture_id = p_fixture_id
      AND ra.role IN (
        'main_referee'::public.fixture_official_role,
        'assistant_referee_1'::public.fixture_official_role,
        'assistant_referee_2'::public.fixture_official_role
      )
      AND r.is_active = true
      AND p.is_active = true
      AND p.role = 'referee'::public.user_role
  ) <> 3 THEN
    RAISE EXCEPTION 'Main referee and both assistant referees must be three distinct active profiles';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.club_id = v_fixture.home_club_id
      AND ml.role = 'starter'::public.lineup_role
      AND ml.confirmed_by IS NOT NULL
      AND ml.confirmed_at IS NOT NULL
  ) OR NOT EXISTS (
    SELECT 1 FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.club_id = v_fixture.away_club_id
      AND ml.role = 'starter'::public.lineup_role
      AND ml.confirmed_by IS NOT NULL
      AND ml.confirmed_at IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Both teams must have at least one confirmed starter in match_lineups';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.role IN ('starter'::public.lineup_role,'substitute'::public.lineup_role)
      AND (ml.confirmed_by IS NULL OR ml.confirmed_at IS NULL)
  ) THEN
    RAISE EXCEPTION 'Every starter and substitute must be confirmed before kick-off';
  END IF;

  IF v_fixture.status = 'in_progress'::public.fixture_status
     AND EXISTS (
       SELECT 1 FROM public.match_events AS me
       WHERE me.fixture_id = p_fixture_id
         AND me.event_type = 'match_start'::public.match_event_type
         AND me.is_cancelled = false
     ) THEN
    SELECT me.id INTO v_event_id
    FROM public.match_events AS me
    WHERE me.fixture_id = p_fixture_id
      AND me.event_type = 'match_start'::public.match_event_type
      AND me.is_cancelled = false
    ORDER BY me.sequence
    LIMIT 1;

    RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'event_id',v_event_id,'already_started',true);
  END IF;

  IF v_fixture.status <> 'scheduled'::public.fixture_status THEN
    RAISE EXCEPTION 'Only a scheduled fixture can be started';
  END IF;

  INSERT INTO public.match_events (
    fixture_id,minute,added_time,period,event_type,club_id,
    home_score_at_event,away_score_at_event,entered_by,notes
  )
  VALUES (
    p_fixture_id,1,0,1,'match_start'::public.match_event_type,v_fixture.home_club_id,
    0,0,v_uid,'Match started by the appointed start operator'
  )
  RETURNING id INTO v_event_id;

  UPDATE public.fixtures
  SET status = 'in_progress'::public.fixture_status,
      updated_at = now()
  WHERE id = p_fixture_id;

  RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'event_id',v_event_id,'already_started',false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.record_match_event(
  p_fixture_id uuid,
  p_event_type public.match_event_type,
  p_club_id uuid,
  p_player_id uuid DEFAULT NULL,
  p_secondary_player_id uuid DEFAULT NULL,
  p_minute smallint DEFAULT 1,
  p_added_time smallint DEFAULT 0,
  p_period smallint DEFAULT 1,
  p_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_scope uuid;
  v_is_admin boolean;
  v_home_score integer;
  v_away_score integer;
  v_event_id uuid;
  v_sequence integer;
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

  IF p_event_type IN ('match_start'::public.match_event_type,'match_end'::public.match_event_type) THEN
    RAISE EXCEPTION 'Use start_match/end_match for lifecycle events';
  END IF;

  IF p_minute < 1 OR p_added_time < 0 OR p_period < 1 OR p_period > 5 THEN
    RAISE EXCEPTION 'Invalid match clock values' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_fixture
  FROM public.fixtures AS f
  WHERE f.id = p_fixture_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Fixture not found' USING ERRCODE = '02000';
  END IF;

  IF v_fixture.status <> 'in_progress'::public.fixture_status THEN
    RAISE EXCEPTION 'Events can only be recorded while the match is in progress';
  END IF;

  IF p_club_id IS NULL OR p_club_id NOT IN (v_fixture.home_club_id,v_fixture.away_club_id) THEN
    RAISE EXCEPTION 'Event club must be one of the two fixture clubs' USING ERRCODE = '22023';
  END IF;

  IF p_player_id IS NULL THEN
    RAISE EXCEPTION 'Every match event must be attributed to a player in the official lineup'
      USING ERRCODE = '22023';
  END IF;

  IF p_event_type = 'substitution_on'::public.match_event_type
     AND p_secondary_player_id IS NULL THEN
    RAISE EXCEPTION 'A substitution event must include the player leaving the field'
      USING ERRCODE = '22023';
  END IF;

  v_is_admin := public.match_is_admin_for_fixture(p_fixture_id);
  SELECT ma.scope_club_id INTO v_scope
  FROM public.match_admin_assignments AS ma
  WHERE ma.fixture_id = p_fixture_id
    AND ma.profile_id = v_uid
    AND ma.status IN ('assigned','accepted','active')
  LIMIT 1;

  IF NOT v_is_admin AND v_scope IS DISTINCT FROM p_club_id THEN
    RAISE EXCEPTION 'Observer is not assigned to this team-side scope' USING ERRCODE = '42501';
  END IF;

  IF p_player_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.club_id = p_club_id
      AND ml.player_id = p_player_id
      AND ml.role IN ('starter'::public.lineup_role,'substitute'::public.lineup_role)
  ) THEN
    RAISE EXCEPTION 'Primary player must belong to the selected fixture lineup' USING ERRCODE = '22023';
  END IF;

  IF p_secondary_player_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.match_lineups AS ml
    WHERE ml.fixture_id = p_fixture_id
      AND ml.club_id = p_club_id
      AND ml.player_id = p_secondary_player_id
      AND ml.role IN ('starter'::public.lineup_role,'substitute'::public.lineup_role)
  ) THEN
    RAISE EXCEPTION 'Secondary player must belong to the selected fixture lineup' USING ERRCODE = '22023';
  END IF;

  SELECT
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_fixture.home_club_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_fixture.away_club_id)
    )::integer,
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_fixture.away_club_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_fixture.home_club_id)
    )::integer
  INTO v_home_score,v_away_score
  FROM public.match_events AS me
  WHERE me.fixture_id = p_fixture_id
    AND me.is_cancelled = false;

  IF p_event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type) THEN
    IF p_club_id = v_fixture.home_club_id THEN v_home_score := v_home_score + 1;
    ELSE v_away_score := v_away_score + 1;
    END IF;
  ELSIF p_event_type = 'own_goal'::public.match_event_type THEN
    IF p_club_id = v_fixture.home_club_id THEN v_away_score := v_away_score + 1;
    ELSE v_home_score := v_home_score + 1;
    END IF;
  END IF;

  INSERT INTO public.match_events (
    fixture_id,minute,added_time,period,event_type,player_id,secondary_player_id,
    club_id,home_score_at_event,away_score_at_event,notes,entered_by
  )
  VALUES (
    p_fixture_id,p_minute,p_added_time,p_period,p_event_type,p_player_id,p_secondary_player_id,
    p_club_id,v_home_score,v_away_score,left(NULLIF(trim(p_notes),''),500),v_uid
  )
  RETURNING id,sequence INTO v_event_id,v_sequence;

  RETURN jsonb_build_object(
    'ok',true,'event_id',v_event_id,'sequence',v_sequence,
    'home_score',v_home_score,'away_score',v_away_score
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.end_match(
  p_fixture_id uuid,
  p_minute smallint DEFAULT NULL,
  p_period smallint DEFAULT 2
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_fixture public.fixtures%ROWTYPE;
  v_is_operator boolean;
  v_minute integer;
  v_home_score integer;
  v_away_score integer;
  v_event_id uuid;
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

  SELECT ma.is_start_operator INTO v_is_operator
  FROM public.match_admin_assignments AS ma
  WHERE ma.fixture_id = p_fixture_id
    AND ma.profile_id = v_uid
    AND ma.status IN ('assigned','accepted','active')
  LIMIT 1;

  IF v_is_operator IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'Only the Match Start Operator can end the match' USING ERRCODE = '42501';
  END IF;

  IF v_fixture.status = 'completed'::public.fixture_status
     AND EXISTS (
       SELECT 1 FROM public.match_events AS me
       WHERE me.fixture_id = p_fixture_id
         AND me.event_type = 'match_end'::public.match_event_type
         AND me.is_cancelled = false
     ) THEN
    SELECT mr.home_goals,mr.away_goals INTO v_home_score,v_away_score
    FROM public.match_results AS mr WHERE mr.fixture_id = p_fixture_id;

    RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'already_ended',true,
      'home_goals',v_home_score,'away_goals',v_away_score);
  END IF;

  IF v_fixture.status <> 'in_progress'::public.fixture_status THEN
    RAISE EXCEPTION 'Only an in-progress match can be ended';
  END IF;

  SELECT GREATEST(1,LEAST(120,COALESCE(p_minute,MAX(me.minute),90)))
  INTO v_minute
  FROM public.match_events AS me
  WHERE me.fixture_id = p_fixture_id
    AND me.is_cancelled = false
    AND me.event_type <> 'match_start'::public.match_event_type
    AND me.event_type <> 'match_end'::public.match_event_type;

  SELECT
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_fixture.home_club_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_fixture.away_club_id)
    )::integer,
    COUNT(*) FILTER (
      WHERE (me.event_type IN ('goal'::public.match_event_type,'penalty_scored'::public.match_event_type)
             AND me.club_id = v_fixture.away_club_id)
         OR (me.event_type = 'own_goal'::public.match_event_type AND me.club_id = v_fixture.home_club_id)
    )::integer
  INTO v_home_score,v_away_score
  FROM public.match_events AS me
  WHERE me.fixture_id = p_fixture_id
    AND me.is_cancelled = false;

  INSERT INTO public.match_events (
    fixture_id,minute,added_time,period,event_type,club_id,
    home_score_at_event,away_score_at_event,entered_by,notes
  )
  VALUES (
    p_fixture_id,v_minute,0,GREATEST(1,LEAST(5,COALESCE(p_period,2))),
    'match_end'::public.match_event_type,v_fixture.home_club_id,
    v_home_score,v_away_score,v_uid,'Match ended by the appointed start operator'
  )
  RETURNING id INTO v_event_id;

  PERFORM public.recalculate_match_player_stats(p_fixture_id);
  PERFORM public.recalculate_match_result(p_fixture_id);

  SELECT mr.home_goals,mr.away_goals INTO v_home_score,v_away_score
  FROM public.match_results AS mr
  WHERE mr.fixture_id = p_fixture_id;

  UPDATE public.fixtures
  SET status = 'completed'::public.fixture_status,
      updated_at = now()
  WHERE id = p_fixture_id;

  RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'event_id',v_event_id,
    'home_goals',v_home_score,'away_goals',v_away_score,'awaiting_referee_approval',true);
END;
$function$;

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
    RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'already_official',true,
      'home_goals',v_result.home_goals,'away_goals',v_result.away_goals);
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

  RETURN jsonb_build_object('ok',true,'fixture_id',p_fixture_id,'official',true,
    'home_goals',v_result.home_goals,'away_goals',v_result.away_goals);
END;
$function$;

CREATE OR REPLACE FUNCTION public.void_match_event(p_event_id uuid,p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := (SELECT auth.uid());
  v_event public.match_events%ROWTYPE;
  v_fixture public.fixtures%ROWTYPE;
  v_is_admin boolean;
  v_scope uuid;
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

  IF NULLIF(trim(p_reason),'') IS NULL THEN
    RAISE EXCEPTION 'A written correction reason is required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_event
  FROM public.match_events AS me
  WHERE me.id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Event not found' USING ERRCODE = '02000';
  END IF;

  SELECT * INTO v_fixture
  FROM public.fixtures AS f
  WHERE f.id = v_event.fixture_id
  FOR UPDATE;

  IF v_fixture.status = 'official'::public.fixture_status
     OR EXISTS (
       SELECT 1 FROM public.match_results AS mr
       WHERE mr.fixture_id = v_event.fixture_id AND mr.is_official = true
     ) THEN
    RAISE EXCEPTION 'Official match events are locked; submit a controlled correction request'
      USING ERRCODE = '42501';
  END IF;

  IF v_event.event_type IN ('match_start'::public.match_event_type,'match_end'::public.match_event_type) THEN
    RAISE EXCEPTION 'Lifecycle markers cannot be voided through the normal event correction endpoint';
  END IF;

  v_is_admin := public.match_is_admin_for_fixture(v_event.fixture_id);
  SELECT ma.scope_club_id INTO v_scope
  FROM public.match_admin_assignments AS ma
  WHERE ma.fixture_id = v_event.fixture_id
    AND ma.profile_id = v_uid
    AND ma.status IN ('assigned','accepted','active')
  LIMIT 1;

  IF NOT v_is_admin AND v_scope IS DISTINCT FROM v_event.club_id THEN
    RAISE EXCEPTION 'Only the event-side observer or league manager can correct this event'
      USING ERRCODE = '42501';
  END IF;

  IF v_event.is_cancelled THEN
    RETURN jsonb_build_object('ok',true,'event_id',p_event_id,'already_cancelled',true);
  END IF;

  UPDATE public.match_events
  SET is_cancelled = true,
      cancelled_by = v_uid,
      cancelled_at = now(),
      cancellation_reason = left(trim(p_reason),500),
      updated_at = now()
  WHERE id = p_event_id;

  IF v_fixture.status = 'completed'::public.fixture_status THEN
    PERFORM public.recalculate_match_result(v_event.fixture_id);
  END IF;

  RETURN jsonb_build_object('ok',true,'event_id',p_event_id,'cancelled',true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.trg_match_lineups_sync_derivatives()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_fixture_id uuid;
  v_status public.fixture_status;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_fixture_id := OLD.fixture_id;
  ELSE
    v_fixture_id := NEW.fixture_id;
  END IF;

  SELECT f.status INTO v_status
  FROM public.fixtures AS f
  WHERE f.id = v_fixture_id;

  IF v_status IS NOT NULL AND v_status <> 'official'::public.fixture_status THEN
    PERFORM public.recalculate_match_player_stats(v_fixture_id);
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_match_lineups_sync_derivatives ON public.match_lineups;
CREATE TRIGGER trg_match_lineups_sync_derivatives
AFTER INSERT OR UPDATE OR DELETE ON public.match_lineups
FOR EACH ROW
EXECUTE FUNCTION public.trg_match_lineups_sync_derivatives();

CREATE OR REPLACE FUNCTION public.trg_sync_match_event_derivatives()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_fixture_id uuid;
  v_status public.fixture_status;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_fixture_id := OLD.fixture_id;
  ELSE
    v_fixture_id := NEW.fixture_id;
  END IF;

  SELECT f.status INTO v_status
  FROM public.fixtures AS f
  WHERE f.id = v_fixture_id;

  IF v_status IS NOT NULL AND v_status <> 'official'::public.fixture_status THEN
    PERFORM public.recalculate_match_player_stats(v_fixture_id);
    IF v_status = 'completed'::public.fixture_status THEN
      PERFORM public.recalculate_match_result(v_fixture_id);
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_match_events_sync_derivatives ON public.match_events;
CREATE TRIGGER trg_match_events_sync_derivatives
AFTER INSERT OR UPDATE OF event_type,player_id,secondary_player_id,club_id,is_cancelled OR DELETE
ON public.match_events
FOR EACH ROW
EXECUTE FUNCTION public.trg_sync_match_event_derivatives();

DROP TRIGGER IF EXISTS trg_official_result_standings ON public.match_results;
DROP TRIGGER IF EXISTS trg_official_result_correction ON public.match_results;
DROP TRIGGER IF EXISTS trg_result_de_ratification ON public.match_results;

CREATE TRIGGER trg_match_results_recalculate_standings
AFTER INSERT OR UPDATE OF is_official,home_goals,away_goals OR DELETE
ON public.match_results
FOR EACH ROW
EXECUTE FUNCTION public.trg_recalculate_official_standings();

-- The old synchronous pipeline uses obsolete event enum values and mutates DNA/
-- Passport from an incompatible legacy model. The event-ledger migration owns match
-- outputs; a future, separately reviewed analytics pipeline may consume the ledger.
CREATE OR REPLACE FUNCTION public.trg_guard_fixture_status_transition()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.status = 'in_progress'::public.fixture_status
     AND OLD.status IS DISTINCT FROM NEW.status
     AND NOT EXISTS (
       SELECT 1 FROM public.match_events AS me
       WHERE me.fixture_id = NEW.id
         AND me.event_type = 'match_start'::public.match_event_type
         AND me.is_cancelled = false
     ) THEN
    RAISE EXCEPTION 'Fixture cannot start without a committed match_start event'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.status = 'completed'::public.fixture_status
     AND OLD.status IS DISTINCT FROM NEW.status
     AND (
       NOT EXISTS (
         SELECT 1 FROM public.match_events AS me
         WHERE me.fixture_id = NEW.id
           AND me.event_type = 'match_end'::public.match_event_type
           AND me.is_cancelled = false
       )
       OR NOT EXISTS (
         SELECT 1 FROM public.match_results AS mr
         WHERE mr.fixture_id = NEW.id
           AND mr.is_official = false
       )
     ) THEN
    RAISE EXCEPTION 'Fixture cannot complete without a match_end event and a derived provisional result'
      USING ERRCODE = '23514';
  END IF;

  IF NEW.status = 'official'::public.fixture_status
     AND OLD.status IS DISTINCT FROM NEW.status
     AND NOT EXISTS (
       SELECT 1 FROM public.match_results AS mr
       WHERE mr.fixture_id = NEW.id
         AND mr.is_official = true
         AND mr.ratified_by IS NOT NULL
         AND mr.ratified_at IS NOT NULL
     ) THEN
    RAISE EXCEPTION 'Fixture cannot be official without a ratified match result'
      USING ERRCODE = '23514';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_guard_fixture_status_transition ON public.fixtures;
CREATE TRIGGER trg_guard_fixture_status_transition
BEFORE UPDATE OF status ON public.fixtures
FOR EACH ROW
EXECUTE FUNCTION public.trg_guard_fixture_status_transition();

CREATE OR REPLACE FUNCTION public.trg_fixture_completion_pipeline()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF OLD.status IS DISTINCT FROM NEW.status
     AND NEW.status = 'completed'::public.fixture_status THEN
    PERFORM pg_notify(
      'match_pipeline',
      json_build_object(
        'fixture_id',NEW.id,
        'league_id',NEW.league_id,
        'event','fixture_completed',
        'source','option_c_event_ledger'
      )::text
    );
  END IF;
  RETURN NEW;
END;
$function$;

-- Observer assignments: managers appoint; assigned users can view their own row.
REVOKE ALL ON TABLE public.match_admin_assignments FROM anon;
GRANT SELECT,INSERT,UPDATE,DELETE ON TABLE public.match_admin_assignments TO authenticated;

DO $policy$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'match_admin_assignments'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.match_admin_assignments',r.policyname);
  END LOOP;
END;
$policy$;

CREATE POLICY match_admin_assignments_read
ON public.match_admin_assignments
FOR SELECT TO authenticated
USING (
  profile_id = (SELECT auth.uid())
  OR public.match_is_admin_for_fixture(fixture_id)
);

CREATE POLICY match_admin_assignments_manage
ON public.match_admin_assignments
FOR ALL TO authenticated
USING (public.match_is_admin_for_fixture(fixture_id))
WITH CHECK (public.match_is_admin_for_fixture(fixture_id));

-- The event ledger is read through assignment-aware RLS. All writes use the RPCs.
REVOKE ALL ON TABLE public.match_events FROM anon;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON TABLE public.match_events FROM authenticated;
GRANT SELECT ON TABLE public.match_events TO authenticated;

DO $policy$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND tablename = 'match_events'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.match_events',r.policyname);
  END LOOP;
END;
$policy$;

CREATE POLICY match_events_read_assigned
ON public.match_events
FOR SELECT TO authenticated
USING (public.can_read_match_events(fixture_id));

-- These are derived outputs. Authenticated clients may read but never write them.
REVOKE ALL ON TABLE public.match_results FROM anon;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON TABLE public.match_results FROM authenticated;
GRANT SELECT ON TABLE public.match_results TO authenticated;

REVOKE ALL ON TABLE public.player_match_stats FROM anon;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON TABLE public.player_match_stats FROM authenticated;
GRANT SELECT ON TABLE public.player_match_stats TO authenticated;

REVOKE ALL ON TABLE public.standings FROM anon;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON TABLE public.standings FROM authenticated;
GRANT SELECT ON TABLE public.standings TO authenticated;

-- No anonymous direct reads of player identity rows; public profiles are served
-- through the explicitly-minimised get_player_profile RPC added in the next migration.
REVOKE ALL ON TABLE public.players FROM anon;

REVOKE ALL ON FUNCTION public.match_is_admin_for_fixture(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.match_is_admin_for_fixture(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.can_read_match_events(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.can_read_match_events(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.assign_match_event_sequence() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.recalculate_match_player_stats(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.recalculate_match_result(uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.recalculate_match_standings(uuid,uuid) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.trg_recalculate_official_standings() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.trg_recalculate_player_match_stats() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.trg_sync_match_event_derivatives() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.trg_match_lineups_sync_derivatives() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.trg_guard_fixture_status_transition() FROM PUBLIC,anon,authenticated;

REVOKE ALL ON FUNCTION public.start_match(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.start_match(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.record_match_event(uuid,public.match_event_type,uuid,uuid,uuid,smallint,smallint,smallint,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.record_match_event(uuid,public.match_event_type,uuid,uuid,uuid,smallint,smallint,smallint,text) TO authenticated;
REVOKE ALL ON FUNCTION public.end_match(uuid,smallint,smallint) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.end_match(uuid,smallint,smallint) TO authenticated;
REVOKE ALL ON FUNCTION public.finalize_match(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.finalize_match(uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.void_match_event(uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.void_match_event(uuid,text) TO authenticated;


-- Final privilege boundary: no direct DML/TRUNCATE/REFERENCES/TRIGGER on the
-- ledger or derived statistics tables. Reads remain subject to the existing RLS.
REVOKE ALL PRIVILEGES ON TABLE
  public.match_events,
  public.match_results,
  public.player_match_stats,
  public.standings
FROM PUBLIC, anon, authenticated;

GRANT SELECT ON TABLE
  public.match_events,
  public.match_results,
  public.player_match_stats,
  public.standings
TO authenticated;

-- Observer assignments are managed exclusively through assign_match_observers().
REVOKE ALL PRIVILEGES ON TABLE public.match_admin_assignments
FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.match_admin_assignments TO authenticated;

COMMIT;
