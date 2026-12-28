# PlayPro Fasa 3B — migration and verification runbook

Tarikh arahan: 2026-12-28  
Project: `wxalcnpsbijxfmnzswxd` (production, confirmed by Owner)  
Branch: `fix/step2-frontend-backend-integration-20261228`  
PR: #62

## Current status

- Owner + CEO sign-off for WO-08, WO-20, WO-35, WO-37, WO-38 and Phase 2C is recorded in `docs/memory/DECISIONS.md`, `docs/memory/BACKLOG.md`, `AGENTS.md`, and `docs/memory/BOUNDARIES.md`.
- Four additive/transactional migrations are present in this branch.
- Public UI data paths have been moved from anonymous direct base-table reads to minimised RPCs and an explicit six-view allowlist.
- `public/match_observer_assign.html` provides a manager screen for assigning Home/Away observers and the start/end operator.
- The production database has only been inspected with read-only catalog/data-count queries in this work session. **No migration/DDL/DML has been applied to production.**
- A Supabase disposable development branch is not available yet. The branch service quoted US$0.01344/hour and requires a separate cost confirmation. No paid branch has been created.

## Migration order

Apply only to a disposable development branch first, after restoring a current production schema/data snapshot with secrets and personal data appropriately protected.

1. `20261228000100_match_observer_foundation.sql`
   - Extends the event enum.
   - Adds `match_events.sequence` and backfills deterministic per-fixture sequence values.
   - Adds the separate `match_admin_assignments` model; official referee roles remain in `referee_assignments`, player participation remains in `match_lineups`.

2. `20261228000200_match_observer_option_c_rpcs.sql`
   - Adds the event-only writer and derived stats/result/standings functions.
   - Adds `assign_match_observers()` so a league manager appoints one Home observer, one Away observer, and one start/end operator.
   - Creates sequence, derivative, status-transition and lineup recalculation triggers.
   - Restricts direct writes to the event ledger and derived tables.
   - Requires two distinct team-side observers (one start/end operator), a main referee and two distinct assistant referees, with confirmed starting/substitute lineups.

3. `20261228000300_public_read_models_and_security.sql`
   - Adds count-only and minimal public data/profile/stats RPCs.
   - Removes anon privileges from all base tables and all but six approved public views.
   - Revokes anonymous EXECUTE from legacy SECURITY DEFINER functions, pins legacy unqualified bodies to a fixed `public, pg_temp` path, and keeps new Fasa 3B functions on `search_path = ''`.

4. `20261228000400_official_result_correction_workflow.sql`
   - Adds the correction audit table.
   - Allows only the appointed main referee or league manager to reopen an official match with a reason.
   - Requires corrected events to be re-ended and re-ratified by the appointed main referee.

Each migration uses a transaction. If a migration fails before COMMIT, PostgreSQL rolls back its transactional changes. Do not attempt a blanket reverse migration after commit; restore from the verified pre-migration snapshot or apply a reviewed forward-fix migration.

## Required test sequence on the development branch

1. Apply all four migrations in order.
2. Run `supabase/tests/20261228_phase3b_security.test.sql`.
3. Inspect the Supabase Security Advisor and compare the post-migration grants/policies with the read-only production snapshot.
4. Test the RPC role matrix:
   - anon: public home stats/profile/read-model RPCs only; no base table SELECT; no match/admin write RPCs.
   - authenticated unrelated user: cannot start, record, end, finalize, correct or read another fixture's events.
   - assigned home observer: can read assigned fixture/lineups and record only home-side events.
   - assigned away observer: can record only away-side events.
   - start/end operator: may call start/end only for their assignment.
   - appointed main referee: may finalize and request an official-result correction.
   - league admin/developer: may assign observers and administer fixtures through `assign_match_observers()`.
5. Match lifecycle: confirm lineup, start, record goal/assist/card/substitution, resume, end, main-referee approval, standings update, event correction, re-end, re-ratification, and standings recalculation.
6. Negative cases: duplicate observer scope, duplicate start operator, same profile covering three referee roles, unconfirmed lineup, player from wrong club, event after end, void without reason, correction of an unapproved result, and correction without a main-referee/admin identity.
7. Verify public UI: count cards, deduplicated league picker, guest player profile, public top scorers, public standings/fixtures, and the six approved views.

## Post-migration security invariants

- The only anon view SELECT grants are: `v_standings`, `v_top_scorers`, `v_profiles_public`, `v_seasons`, `v_venues`, `v_active_suspensions`.
- `anon` has no SELECT on `public.players`, `match_events`, `match_results`, `player_match_stats`, `standings`, audit, KYC, medical, payments or private-notification base objects.
- The only anon-executable SECURITY DEFINER functions are the four safe public read RPCs: `get_public_home_stats`, `get_public_platform_data`, `get_player_profile(uuid)`, `get_player_public_match_stats(uuid)`.
- All new SECURITY DEFINER Fasa 3B functions pin `search_path = ''`; the legacy functions use a fixed `public, pg_temp` path to preserve their existing unqualified object references without putting the caller temp schema first.
- Authenticated clients cannot write directly to `match_events`, `match_results`, `player_match_stats` or `standings`.

## Production deployment gates

Production apply remains blocked until:
- A disposable development database exists and all four migrations + negative tests pass there.
- The production truth export and baseline are generated/reconciled (WO-08).
- The migration diff is reviewed for any object changes not listed above.
- Vercel Preview visual smoke and authenticated Match Observer end-to-end tests pass.
- A pre-deployment snapshot/restore point and post-deployment checks are confirmed.

The Owner/CEO sign-off opens the governance gates, but does not turn an untested migration or preview into a verified production release.
