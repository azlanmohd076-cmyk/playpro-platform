-- PlayPro Fasa 3B — privacy-safe public read models and least-privilege grants.
-- Public pages move to small SECURITY DEFINER RPCs and six approved read views.
-- No anonymous SELECT is retained on public base tables.

BEGIN;

-- The existing v_active_suspensions view is part of the Owner-approved six-view
-- allowlist. The public JSON read model below deliberately exposes only its minimum
-- disciplinary fields and does not include internal reason_notes.
-- v_top_scorers is rebuilt with the same column contract but excludes players whose
-- Passport is not opted in to public visibility.
-- The existing suspension view contains internal reason_notes. Keep its public
-- column contract stable for current consumers but redact that field in the view.
CREATE OR REPLACE VIEW public.v_active_suspensions AS
SELECT
  s.id,
  s.player_id,
  p.full_name AS player_name,
  p."position" AS player_position,
  cl.name AS club_name,
  s.league_id,
  l.name AS league_name,
  s.suspension_reason,
  s.matches_suspended,
  s.matches_served,
  s.matches_suspended - s.matches_served AS matches_remaining,
  NULL::text AS reason_notes,
  s.created_at
FROM public.suspensions AS s
JOIN public.players AS p ON p.id = s.player_id
LEFT JOIN public.clubs AS cl ON cl.id = p.club_id
JOIN public.leagues AS l ON l.id = s.league_id
WHERE s.is_active = true
  AND s.matches_served < s.matches_suspended;

CREATE OR REPLACE VIEW public.v_top_scorers AS
SELECT
  p.id AS player_id,
  p.full_name,
  p.position,
  p.photo_url,
  c.name AS club_name,
  f.league_id,
  sum(pms.goals) AS total_goals,
  sum(pms.assists) AS total_assists,
  count(pms.id) AS matches_played
FROM public.player_match_stats AS pms
JOIN public.players AS p ON p.id=pms.player_id
LEFT JOIN public.clubs AS c ON c.id=p.club_id
JOIN public.fixtures AS f ON f.id=pms.fixture_id
JOIN public.match_results AS mr ON mr.fixture_id=f.id AND mr.is_official=true
WHERE p.is_active=true
  AND p.is_passport_public=true
GROUP BY p.id,p.full_name,p.position,p.photo_url,c.name,f.league_id;

CREATE OR REPLACE FUNCTION public.get_public_home_stats()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT jsonb_build_object(
    'activeLeagues', (
      SELECT COUNT(*)::integer
      FROM public.leagues AS l
      WHERE l.status = 'active'::public.league_status
    ),
    'clubsTotal', (
      SELECT COUNT(*)::integer
      FROM public.clubs AS c
    ),
    'activePlayers', (
      SELECT COUNT(*)::integer
      FROM public.players AS p
      WHERE p.is_active = true
    ),
    'completedMatches', (
      SELECT COUNT(*)::integer
      FROM public.fixtures AS f
      WHERE f.status IN (
        'completed'::public.fixture_status,
        'official'::public.fixture_status
      )
    )
  );
$function$;

CREATE OR REPLACE FUNCTION public.get_public_platform_data()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
  SELECT jsonb_build_object(
    'leagues', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id',l.id,
          'name',l.name,
          'logoUrl',l.logo_url,
          'description',l.description,
          'season',l.season,
          'status',l.status,
          'shareUrlSlug',l.share_url_slug,
          'followerCount',l.follower_count,
          'reputationScore',l.reputation_score,
          'reputationBand',l.reputation_band,
          'qualityTier',CASE WHEN qt.id IS NULL THEN NULL ELSE jsonb_build_object(
            'name',qt.name,'code',qt.code,'scalar',qt.scalar
          ) END
        )
        ORDER BY l.follower_count DESC NULLS LAST,l.name
      )
      FROM public.leagues AS l
      LEFT JOIN public.league_quality_tiers AS qt ON qt.id = l.quality_tier_id
      WHERE l.status = 'active'::public.league_status
    ),'[]'::jsonb),

    'clubs', COALESCE((
      SELECT jsonb_agg(
        jsonb_build_object(
          'id',c.id,
          'name',c.name,
          'logoUrl',c.logo_url,
          'yearFounded',c.year_founded,
          'homeVenue',c.home_venue,
          'colours',c.colours,
          'awayColours',c.away_colours,
          'description',c.description,
          'websiteUrl',c.website_url,
          'foundingStory',c.founding_story,
          'clubType',c.club_type,
          'membershipOpen',c.membership_open,
          'dnaTechnical',c.dna_technical,
          'dnaPhysical',c.dna_physical,
          'dnaMental',c.dna_mental,
          'dnaTactical',c.dna_tactical,
          'dnaOverall',c.dna_overall,
          'clubPassportScore',c.club_passport_score,
          'clubPassportBand',c.club_passport_band,
          'reputationScore',c.reputation_score,
          'reputationBand',c.reputation_band,
          'shareUrlSlug',c.share_url_slug,
          'followerCount',c.follower_count
        )
        ORDER BY c.name
      )
      FROM public.clubs AS c
    ),'[]'::jsonb),

    'players', COALESCE((
      SELECT jsonb_agg(x.player_json ORDER BY x.dna_order DESC NULLS LAST,x.name_order)
      FROM (
        SELECT
          jsonb_build_object(
            'id',p.id,
            'fullName',p.full_name,
            'displayName',COALESCE(p.preferred_name,p.full_name),
            'preferredName',p.preferred_name,
            'position',p.position,
            'bestPosition',p.best_position,
            'age',CASE WHEN p.date_of_birth IS NULL THEN NULL
              ELSE date_part('year',age(CURRENT_DATE,p.date_of_birth))::integer END,
            'clubId',p.club_id,
            'clubName',c.name,
            'photoUrl',p.photo_url,
            'nationality',p.nationality,
            'heightCm',p.height_cm,
            'weightKg',p.weight_kg,
            'jerseyNumber',p.jersey_number,
            'passportScore',p.passport_score,
            'passportBand',p.passport_band,
            'dnaOverall',p.dna_overall,
            'dnaTechnical',p.dna_technical,
            'dnaPhysical',p.dna_physical,
            'dnaMental',p.dna_mental,
            'dnaTactical',p.dna_tactical,
            'dnaBand',p.dna_band,
            'potentialScore',p.potential_score,
            'potentialCategory',p.potential_category,
            'shareUrlSlug',p.share_url_slug,
            'followerCount',p.follower_count
          ) AS player_json,
          p.dna_overall AS dna_order,
          COALESCE(p.preferred_name,p.full_name) AS name_order
        FROM public.players AS p
        LEFT JOIN public.clubs AS c ON c.id = p.club_id
        WHERE p.is_active = true
          AND p.is_passport_public = true
        ORDER BY p.dna_overall DESC NULLS LAST,COALESCE(p.preferred_name,p.full_name)
        LIMIT 100
      ) AS x
    ),'[]'::jsonb),

    'standings', COALESCE((
      SELECT jsonb_agg(to_jsonb(s) ORDER BY s.league_id,s.position)
      FROM public.v_standings AS s
    ),'[]'::jsonb),

    'topScorers', COALESCE((
      SELECT jsonb_agg(to_jsonb(t) ORDER BY t.total_goals DESC NULLS LAST,t.full_name)
      FROM public.v_top_scorers AS t
    ),'[]'::jsonb),

    'suspensions', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'id',s.id,
        'playerId',s.player_id,
        'playerName',s.player_name,
        'playerPosition',s.player_position,
        'clubName',s.club_name,
        'leagueId',s.league_id,
        'leagueName',s.league_name,
        'suspensionReason',s.suspension_reason,
        'matchesSuspended',s.matches_suspended,
        'matchesServed',s.matches_served,
        'matchesRemaining',s.matches_remaining,
        'isActive',s.matches_remaining > 0
      ) ORDER BY s.created_at DESC NULLS LAST)
      FROM public.v_active_suspensions AS s
    ),'[]'::jsonb),

    'fixtures', COALESCE((
      SELECT jsonb_agg(x.fixture_json ORDER BY x.match_date NULLS LAST,x.fixture_id)
      FROM (
        SELECT
          jsonb_build_object(
            'id',f.id,
            'leagueId',f.league_id,
            'matchDate',f.match_date,
            'status',f.status,
            'venue',f.venue,
            'homeClubId',f.home_club_id,
            'awayClubId',f.away_club_id,
            'homeClub',jsonb_build_object('id',hc.id,'name',hc.name,'logoUrl',hc.logo_url),
            'awayClub',jsonb_build_object('id',ac.id,'name',ac.name,'logoUrl',ac.logo_url),
            'matchResults',CASE WHEN mr.is_official THEN jsonb_build_array(
              jsonb_build_object('homeGoals',mr.home_goals,'awayGoals',mr.away_goals,'isOfficial',true)
            ) ELSE '[]'::jsonb END,
            'leagueName',l.name
          ) AS fixture_json,
          f.match_date,
          f.id AS fixture_id
        FROM public.fixtures AS f
        JOIN public.clubs AS hc ON hc.id = f.home_club_id
        JOIN public.clubs AS ac ON ac.id = f.away_club_id
        JOIN public.leagues AS l ON l.id = f.league_id
        LEFT JOIN public.match_results AS mr ON mr.fixture_id = f.id
        WHERE f.status <> 'cancelled'::public.fixture_status
        ORDER BY f.match_date NULLS LAST,f.id
        LIMIT 100
      ) AS x
    ),'[]'::jsonb)
  );
$function$;

CREATE OR REPLACE FUNCTION public.get_player_profile(p_player_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_player record;
  v_is_owner boolean;
  v_is_public boolean;
BEGIN
  SELECT
    p.id,
    p.profile_id,
    p.full_name,
    p.preferred_name,
    p.position,
    p.best_position,
    p.preferred_foot,
    p.photo_url,
    p.date_of_birth,
    p.biography,
    p.nationality,
    p.height_cm,
    p.weight_kg,
    p.jersey_number,
    p.is_passport_public,
    p.dna_overall,
    p.dna_technical,
    p.dna_physical,
    p.dna_mental,
    p.dna_tactical,
    p.dna_goalkeeper,
    p.dna_band,
    p.potential_score,
    p.potential_category,
    p.follower_count,
    p.share_url_slug,
    c.name AS club_name,
    c.logo_url AS club_logo_url
  INTO v_player
  FROM public.players AS p
  LEFT JOIN public.clubs AS c ON c.id = p.club_id
  WHERE p.id = p_player_id
    AND p.is_active = true;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok',false,'restricted',false,'player',NULL);
  END IF;

  v_is_owner := v_player.profile_id IS NOT NULL
    AND v_player.profile_id = (SELECT auth.uid());
  v_is_public := COALESCE(v_player.is_passport_public,false);

  IF NOT v_is_public AND NOT v_is_owner THEN
    RETURN jsonb_build_object(
      'ok',false,
      'restricted',true,
      'player',jsonb_build_object(
        'id',v_player.id,
        'preferred_name',COALESCE(v_player.preferred_name,'Pemain'),
        'position',v_player.position,
        'photo_url',v_player.photo_url
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'ok',true,
    'restricted',false,
    'player',jsonb_build_object(
      'id',v_player.id,
      'full_name',v_player.full_name,
      'preferred_name',COALESCE(v_player.preferred_name,v_player.full_name),
      'position',v_player.position,
      'best_position',v_player.best_position,
      'preferred_foot',v_player.preferred_foot,
      'photo_url',v_player.photo_url,
      'age_years',CASE WHEN v_player.date_of_birth IS NULL THEN NULL
        ELSE date_part('year',age(CURRENT_DATE,v_player.date_of_birth))::integer END,
      'biography',v_player.biography,
      'bio',v_player.biography,
      'nationality',v_player.nationality,
      'height_cm',v_player.height_cm,
      'weight_kg',v_player.weight_kg,
      'jersey_number',v_player.jersey_number,
      'club_name',v_player.club_name,
      'club_logo_url',v_player.club_logo_url,
      'dna_overall',v_player.dna_overall,
      'dna_technical',v_player.dna_technical,
      'dna_physical',v_player.dna_physical,
      'dna_mental',v_player.dna_mental,
      'dna_tactical',v_player.dna_tactical,
      'dna_goalkeeper',v_player.dna_goalkeeper,
      'dna_band',v_player.dna_band,
      'potential_score',v_player.potential_score,
      'potential_category',v_player.potential_category,
      'follower_count',v_player.follower_count,
      'share_url_slug',v_player.share_url_slug
    ),
    'attributes','{}'::jsonb
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.get_player_public_match_stats(p_player_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_public boolean;
  v_result jsonb;
BEGIN
  SELECT p.is_active AND (p.is_passport_public OR p.profile_id = (SELECT auth.uid()))
  INTO v_public
  FROM public.players AS p
  WHERE p.id = p_player_id;

  IF COALESCE(v_public,false) IS NOT TRUE THEN
    RETURN jsonb_build_object('ok',false,'restricted',true);
  END IF;

  SELECT jsonb_build_object(
    'ok',true,
    'apps',COUNT(DISTINCT pms.fixture_id)::integer,
    'minutes',COALESCE(SUM(pms.minutes_played),0)::integer,
    'goals',COALESCE(SUM(pms.goals),0)::integer,
    'assists',COALESCE(SUM(pms.assists),0)::integer,
    'yellowCards',COALESCE(SUM(pms.yellow_cards),0)::integer,
    'redCards',COALESCE(SUM(pms.red_cards),0)::integer
  )
  INTO v_result
  FROM public.player_match_stats AS pms
  JOIN public.match_results AS mr
    ON mr.fixture_id = pms.fixture_id
   AND mr.is_official = true
  WHERE pms.player_id = p_player_id;

  RETURN COALESCE(v_result,jsonb_build_object('ok',true,'apps',0,'minutes',0,'goals',0,'assists',0,'yellowCards',0,'redCards',0));
END;
$function$;

-- All anonymous direct table reads are revoked. Public UI uses the safe RPCs below
-- plus the six explicitly approved views; authenticated app access remains governed
-- by the existing role/ownership RLS policies.
DO $tables$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.relname
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r','p','m','f')
  LOOP
    EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.%I FROM anon',r.relname);
  END LOOP;
END;
$tables$;

DO $views$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.relname
    FROM pg_class AS c
    JOIN pg_namespace AS n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind = 'v'
  LOOP
    EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.%I FROM anon',r.relname);
  END LOOP;
END;
$views$;

-- v_profiles_public is a deliberately narrow projection; make it owner-context
-- because anonymous callers must not regain SELECT on the underlying profiles table.
ALTER VIEW public.v_profiles_public RESET (security_invoker);

GRANT SELECT ON TABLE
  public.v_standings,
  public.v_top_scorers,
  public.v_profiles_public,
  public.v_seasons,
  public.v_venues,
  public.v_active_suspensions
TO anon;

-- Keep untrusted roles from creating objects in the exposed schema and shadowing
-- names used by legacy SECURITY DEFINER bodies.
REVOKE CREATE ON SCHEMA public FROM PUBLIC,anon,authenticated;

-- Revoke default PUBLIC execute from existing SECURITY DEFINER functions. Preserve
-- only the authenticated/service_role permissions they already had; anonymous
-- execution is removed. Unpinned legacy functions are pinned to public,pg_temp to
-- preserve their existing unqualified references while preventing caller search-path
-- injection. New Fasa 3B SECURITY DEFINER functions above use search_path = ''.
DO $functions$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT
      p.oid,
      n.nspname,
      p.proname,
      pg_get_function_identity_arguments(p.oid) AS identity_args,
      p.prorettype = 'trigger'::regtype AS is_trigger,
      COALESCE(array_to_string(p.proconfig,','),'') AS config,
      has_function_privilege('authenticated',p.oid,'EXECUTE') AS authenticated_had_execute,
      has_function_privilege('service_role',p.oid,'EXECUTE') AS service_role_had_execute
    FROM pg_proc AS p
    JOIN pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prosecdef = true
  LOOP
    EXECUTE format(
      'REVOKE ALL PRIVILEGES ON FUNCTION %I.%I(%s) FROM PUBLIC,anon',
      r.nspname,r.proname,r.identity_args
    );

    IF r.is_trigger THEN
      EXECUTE format(
        'REVOKE ALL PRIVILEGES ON FUNCTION %I.%I(%s) FROM authenticated,service_role',
        r.nspname,r.proname,r.identity_args
      );
    ELSE
      IF r.authenticated_had_execute THEN
        EXECUTE format(
          'GRANT EXECUTE ON FUNCTION %I.%I(%s) TO authenticated',
          r.nspname,r.proname,r.identity_args
        );
      END IF;
      IF r.service_role_had_execute THEN
        EXECUTE format(
          'GRANT EXECUTE ON FUNCTION %I.%I(%s) TO service_role',
          r.nspname,r.proname,r.identity_args
        );
      END IF;
    END IF;

    -- New Fasa 3B functions already use search_path = '' and schema-qualified
    -- references. Every legacy function gets the fixed public,pg_temp path;
    -- even existing search_path=public definitions must exclude caller temp schemas.
    IF position('search_path=""' IN replace(r.config,' ','')) = 0 THEN
      EXECUTE format(
        'ALTER FUNCTION %I.%I(%s) SET search_path = public, pg_temp',
        r.nspname,r.proname,r.identity_args
      );
    END IF;
  END LOOP;
END;
$functions$;

ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;

REVOKE ALL ON FUNCTION public.get_public_home_stats() FROM PUBLIC,authenticated,anon;
GRANT EXECUTE ON FUNCTION public.get_public_home_stats() TO anon,authenticated;

REVOKE ALL ON FUNCTION public.get_public_platform_data() FROM PUBLIC,authenticated,anon;
GRANT EXECUTE ON FUNCTION public.get_public_platform_data() TO anon,authenticated;

REVOKE ALL ON FUNCTION public.get_player_profile(uuid) FROM PUBLIC,authenticated,anon;
GRANT EXECUTE ON FUNCTION public.get_player_profile(uuid) TO anon,authenticated;

REVOKE ALL ON FUNCTION public.get_player_public_match_stats(uuid) FROM PUBLIC,authenticated,anon;
GRANT EXECUTE ON FUNCTION public.get_player_public_match_stats(uuid) TO anon,authenticated;

COMMIT;
