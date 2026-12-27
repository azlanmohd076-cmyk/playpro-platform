# Production security audit — 2026-12-28

**Project:** `wxalcnpsbijxfmnzswxd`  
**Method:** read-only catalog, privilege, view-definition and RLS-policy inspection. No customer/player record values were read.  
**Changes made to production:** none.

## Verified findings

| Surface | Live result |
|---|---:|
| Public-schema views | 48 |
| Views with effective `SELECT` for `anon` | 48 |
| Views using default owner-context behaviour | 31 |
| Views configured with `security_invoker=true` | 17 |
| Public `SECURITY DEFINER` functions | 100 |
| Definer functions executable by `anon` | 100 |
| Definer functions without an explicit pinned `search_path` | 33 |
| Base `players` table: effective `SELECT` for `anon` | Yes |

The requested count of 31 matches the number of views still using default owner-context behaviour. The wider inventory is 48 views, and all 48 currently have an anonymous SELECT grant. A grant finding alone does not prove that every row is returned; the default view execution context can, however, bypass underlying RLS when the owner has elevated privileges.

The base `players` table is a priority issue because its row shape combines public football-profile data with identity, passport, birth-date and contact data, while anonymous SELECT and a public-read policy are present.

## Sensitive view groups requiring immediate review

- Identity and registration: `v_kyc_queue`, `v_pending_registrations`, `v_player_profiles`, `v_player_passport_full`.
- Injury and medical: `v_active_injuries`, `v_player_injuries_medical`, `v_player_injuries_public`, `v_player_injury_history`.
- Payment and receipts: `v_club_payment_status`, `v_overdue_payments`.
- Audit and private notifications: `v_audit_log`, `v_my_notifications`, `v_unread_notification_count`, `v_league_notifications`.
- Officials and compensation: `v_fixture_officials`, `v_fixture_referee_consolidated`.
- Other restricted records: `v_player_transfer_history`, `v_suspension_progress`, `v_disciplinary_appeals`, `v_pipeline_summary`.

## View inventory

All entries are in `public`; all have effective anonymous SELECT:

`public_profiles`, `v_active_injuries`, `v_active_registration_windows`, `v_active_suspensions`, `v_attribute_progression`, `v_audit_log`, `v_club_payment_status`, `v_club_staff`, `v_development_leaderboard`, `v_disciplinary_appeals`, `v_discipline_summary`, `v_dna_leaderboard`, `v_fixture_media`, `v_fixture_officials`, `v_fixture_referee_consolidated`, `v_kyc_queue`, `v_league_notifications`, `v_match_lineups`, `v_match_timeline`, `v_media_feed`, `v_my_notifications`, `v_overdue_payments`, `v_pending_registrations`, `v_pipeline_summary`, `v_player_attributes_public`, `v_player_development_passport`, `v_player_dna_public`, `v_player_eligibility_check`, `v_player_fitness_timeline`, `v_player_injuries_medical`, `v_player_injuries_public`, `v_player_injury_history`, `v_player_market_values_public`, `v_player_passport_full`, `v_player_position_intelligence`, `v_player_profiles`, `v_player_transfer_history`, `v_profiles_public`, `v_reputation_leaderboard`, `v_scout_reports_public`, `v_seasons`, `v_squad_development_report`, `v_standings`, `v_suspension_progress`, `v_top_scorers`, `v_unread_notification_count`, `v_venues`, `v_wonderkid_radar`.

## Remediation sequence (not applied)

1. Establish a deliberate allowlist of minimal public read models needed by the public app. Do not blanket-revoke all views before replacing their legitimate public use cases.
2. Remove anonymous access to private base tables and sensitive views; split public player-profile fields from identity/KYC/contact fields. Use explicit authenticated roles, ownership, assignment and league-capability policies.
3. Keep only approved public views exposed, use `security_invoker=true` after their base grants/RLS are safe, and test the real anonymous UI read paths.
4. For `SECURITY DEFINER` functions, revoke default PUBLIC/anonymous execution and grant only a reviewed allowlist. Pin `search_path` to an empty value, qualify every object name, and check the caller's authenticated identity and capability.
5. Add database tests for anonymous, unrelated authenticated, owner, assigned official, league admin and developer paths. Include negative tests for all restricted data groups.
6. Apply through ordered, reviewed migrations after WO-08 production baseline/export, WO-20 development lane, WO-37 assignment-table evidence, WO-38 result-correction verification and the Phase 2C gates.

## Execution boundary

This file is an evidence report, not a migration. No GRANT, REVOKE, ALTER, CREATE, UPDATE, DELETE or other write statement was run. Blanket revocation now would risk breaking live public pages before replacement read models are available.

Owner's Option C approval for WO-35 is recorded in `docs/memory/DECISIONS.md`. The approval does not itself implement Observer RPCs or remove the outstanding production-DDL gates.
