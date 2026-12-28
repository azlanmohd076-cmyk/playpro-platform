-- PlayPro Fasa 3B — Option C event-ledger foundation.
-- Additive only: no existing business rows are deleted or rewritten.
-- The new enum labels are committed by this migration before later RPC migrations use them.

BEGIN;

ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'match_start';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'match_end';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'shot_on_target';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'shot_off_target';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'pass_successful';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'pass_failed';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'tackle_won';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'tackle_lost';
ALTER TYPE public.match_event_type ADD VALUE IF NOT EXISTS 'interception';

ALTER TABLE public.match_events
  ADD COLUMN IF NOT EXISTS sequence integer;

WITH ranked AS (
  SELECT
    id,
    row_number() OVER (
      PARTITION BY fixture_id
      ORDER BY created_at, id
    )::integer AS next_sequence
  FROM public.match_events
  WHERE sequence IS NULL
)
UPDATE public.match_events AS events
SET sequence = ranked.next_sequence
FROM ranked
WHERE ranked.id = events.id
  AND events.sequence IS NULL;

-- A default is deliberately not set: only the database trigger/RPC assigns sequence.
ALTER TABLE public.match_events
  ALTER COLUMN sequence SET NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_match_events_fixture_sequence
  ON public.match_events(fixture_id, sequence);

-- Observer assignment is separate from referee_assignments:
-- the latter is reserved for main referee, assistant referees and VAR officials.
-- One observer is scoped to the home side and one to the away side.
CREATE TABLE IF NOT EXISTS public.match_admin_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fixture_id uuid NOT NULL
    REFERENCES public.fixtures(id) ON DELETE CASCADE,
  profile_id uuid NOT NULL
    REFERENCES public.profiles(id) ON DELETE RESTRICT,
  scope_club_id uuid NOT NULL
    REFERENCES public.clubs(id) ON DELETE RESTRICT,
  is_start_operator boolean NOT NULL DEFAULT false,
  status text NOT NULL DEFAULT 'assigned'
    CHECK (status IN ('assigned','accepted','active','revoked')),
  assigned_by uuid
    REFERENCES public.profiles(id) ON DELETE SET NULL,
  assigned_at timestamptz NOT NULL DEFAULT now(),
  accepted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT match_admin_assignments_fixture_profile_key
    UNIQUE (fixture_id, profile_id)
);

CREATE INDEX IF NOT EXISTS idx_match_admin_assignments_profile
  ON public.match_admin_assignments(profile_id);

CREATE INDEX IF NOT EXISTS idx_match_admin_assignments_fixture
  ON public.match_admin_assignments(fixture_id);

CREATE UNIQUE INDEX IF NOT EXISTS uq_match_admin_assignments_active_scope
  ON public.match_admin_assignments(fixture_id, scope_club_id)
  WHERE status <> 'revoked';

CREATE UNIQUE INDEX IF NOT EXISTS uq_match_admin_assignments_start_operator
  ON public.match_admin_assignments(fixture_id)
  WHERE is_start_operator AND status <> 'revoked';

ALTER TABLE public.match_admin_assignments ENABLE ROW LEVEL SECURITY;

COMMIT;
