# PlayPro Fasa 3B — migration and verification runbook

Tarikh: 2026-12-28  
Project: `wxalcnpsbijxfmnzswxd` (`playpro-platform`, production)  
Branch: `fix/step2-frontend-backend-integration-20261228`  
PR: #62  
Kos pembangunan tambahan: **RM0** — tiada development branch atau projek Supabase kedua dicipta.

## Status pelaksanaan

Owner memilih pelaksanaan berperingkat terus ke projek utama; keempat-empat migration telah berjaya diterima oleh Supabase Migration API. Setiap fail dilaksanakan sebagai satu migration transaction dan direkodkan dalam migration history:

| Order | Git file (prefix = remote version) | Database migration name | Remote version |
|---|---|---|---|
| 1 | `20261228063653_match_observer_00100_foundation.sql` | `20261228000100_match_observer_foundation` | `20261228063653` |
| 2 | `20261228063708_match_observer_00200_option_c_rpcs.sql` | `20261228000200_match_observer_option_c_rpcs` | `20261228063708` |
| 3 | `20261228063730_match_observer_00300_public_read_models_and_security.sql` | `20261228000300_public_read_models_and_security` | `20261228063730` |
| 4 | `20261228063829_match_observer_00400_official_result_correction_workflow.sql` | `20261228000400_official_result_correction_workflow` | `20261228063829` |

Git file prefixes match the remote migration versions so a later `supabase db push` can recognise these migrations as already applied. The `00100`–`00400` labels remain in the filename suffixes and database migration names.

## Data preservation check

Before migration:
- profiles: 29
- players: 12
- clubs: 4
- leagues: 5
- fixtures/events/results/player match stats/standings: 0

After all four migrations:
- profiles: 29
- players: 12
- clubs: 4
- leagues: 5
- fixtures/events/results/player match stats/standings: 0
- observer assignments: 0
- result correction log rows: 0

Migration 001 backfilled `match_events.sequence`; the table had zero existing rows. No existing business records were deleted or rewritten.

## Migration scope

1. **00100 foundation**
   - Extends the match event enum and adds deterministic per-fixture event sequence.
   - Adds `match_admin_assignments` separately from official referee assignments and player lineups.

2. **00200 Option C RPCs**
   - Adds the event-ledger writer and derived player-stat/result/standings functions.
   - Adds manager-controlled observer assignment, start/end operator, match lifecycle, event correction and referee approval RPCs.
   - Adds sequence, derived-data and fixture-status triggers.
   - Removes direct client write access to the ledger and derived outputs.
   - Requires two distinct team-side observers, one start/end operator, an active main referee and two distinct active assistant referees, with confirmed lineups.
   - Requires the calling profile to be active.

3. **00300 public read models and security**
   - Adds count-only and minimised public data/profile/statistics RPCs.
   - Removes anonymous privileges from public base/partitioned/foreign tables and all materialized views.
   - Leaves anonymous SELECT on exactly six approved views: `v_standings`, `v_top_scorers`, `v_profiles_public`, `v_seasons`, `v_venues`, `v_active_suspensions`.
   - Redacts `reason_notes` in the public suspension view while retaining its existing column contract.
   - Removes anonymous EXECUTE from legacy SECURITY DEFINER functions; pins their search path to `public, pg_temp`. New Fasa 3B SECURITY DEFINER functions use `search_path = ''`.

4. **00400 official-result correction workflow**
   - Adds an RPC-owned correction audit log.
   - Allows only the appointed active main referee or authorised league manager to reopen an official result with a written reason.
   - Requires the re-ended report to be re-derived from the ledger and re-ratified by the appointed active main referee.

## Verification completed

- Supabase migration history contains all four migrations, in order.
- `supabase/tests/20261228_phase3b_security.test.sql` was executed against production. The read-only catalog/privilege DO block completed without exception.
- Anonymous SELECT check: 0/100 base tables, 0/6 materialized views, exactly 6/48 ordinary views.
- The six anonymous views are exactly the approved allowlist above.
- Anonymous SECURITY DEFINER execution: exactly four public read RPCs:
  `get_public_home_stats`, `get_public_platform_data`, `get_player_profile(uuid)`, `get_player_public_match_stats(uuid)`.
- No anonymous access to match writer/correction RPCs or the Option C ledger/derived tables.
- Authenticated roles have no direct INSERT on `match_events`, `match_results`, `player_match_stats`, `standings` or `match_admin_assignments`.
- New Match Observer SECURITY DEFINER RPCs use an empty pinned search path.
- Public home stats and public platform data smoke queries succeeded.
- `v_active_suspensions.reason_notes` is `NULL` in the public projection.

## Remaining verification and inherited findings

The live project has no fixtures, lineups, referee appointments or match events. Therefore a real start → record → end → referee approval → correction/re-ratification lifecycle test cannot be run without creating artificial production records. No such test records were created. Authenticated browser E2E and Vercel Preview visual smoke also remain outstanding (Preview has SSO protection); no GitHub Actions workflow runs were present for this branch at inspection.

Security Advisor still reports inherited items outside the tested anonymous-access boundary:
- 32 views with owner-context/security-definer semantics. Exactly six are granted to anon; the other views have no anon SELECT grant, but authenticated-view and RLS semantics need a separate view-by-view review.
- Six materialized views remain SELECT-able by `authenticated` roles; anon access is revoked. The application has existing readers for some of these. In particular, `mv_player_search_index` and `mv_squad_development` should receive a separate authenticated-data exposure review before wider release.
- 81 legacy SECURITY DEFINER functions remain executable by authenticated roles under their pre-existing grants; their search paths are pinned, but their per-function authorization logic needs a separate review.
- `update_updated_at()` and `compute_match_rating(...)` are SECURITY INVOKER functions with unset search paths (Advisor warning); they are not SECURITY DEFINER functions.
- RLS-without-policy INFO findings include `match_result_correction_log`, which is intentional: client privileges are revoked and access is through approved RPCs. Two other tables (`certified_assessors`, `master_benchmarks`) are pre-existing.
- Leaked password protection is disabled in Auth settings; it is not changed by these migrations.

These inherited findings do not invalidate the passing anonymous-access test, but they must not be described as fully resolved.

## Operational notes

- No paid development branch or second project was created; no new Supabase branch/project costs were incurred.
- All four migration operations returned success and are recorded in the remote migration history.
- This rollout did not produce a destructive rollback. Do not attempt a blanket reverse migration after commit; use a reviewed forward-fix or restore from a verified backup.
- A pre-migration backup/restore rehearsal and reconciliation of the complete production schema baseline (WO-08) remain outstanding.
- No match fixtures or artificial player/result data were seeded in production.

## Release gate

The four schema migrations and the catalog/privilege test have passed on the target production project. PR #62 may be marked Ready for Review for human review; it is **not** a claim that full match lifecycle E2E, visual smoke, inherited Advisor findings or baseline/restore verification are complete. Do not merge until reviewers explicitly accept those residual risks and required UI tests are completed.
