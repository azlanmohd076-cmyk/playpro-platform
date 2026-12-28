import test from 'node:test'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'

const migrationPath = 'supabase/migrations/20261228113000_create_my_coach_profile_owner_scoped_rpc.sql'
const sqlTestPath = 'supabase/tests/coach_profile_owner_scope.sql'

test('Coach creation RPC is self-scoped, idempotent, and dormant by default', async () => {
  const migration = await readFile(migrationPath, 'utf8')

  assert.match(migration, /add constraint coaches_profile_id_unique unique \(profile_id\)/i)
  assert.match(migration, /create or replace function public\.create_my_coach_profile\(\)/i)
  assert.match(migration, /auth\.uid\(\)/i)
  assert.match(migration, /p\.role = 'coach'::public\.user_role/i)
  assert.match(migration, /p\.is_active is true/i)
  assert.match(migration, /profile_id,\s*full_name,\s*club_id,\s*is_active,\s*kyc_status,\s*passport_frame/i)
  assert.match(migration, /values\s*\(\s*v_profile_id,\s*v_full_name,\s*null,\s*false,\s*'unverified',\s*'unverified'/i)
  assert.match(migration, /on conflict \(profile_id\) do nothing/i)
  assert.match(migration, /revoke all on function public\.create_my_coach_profile\(\) from public, anon, authenticated/i)
  assert.match(migration, /grant execute on function public\.create_my_coach_profile\(\) to authenticated/i)
  assert.doesNotMatch(migration, /create_my_coach_profile\s*\(\s*p_/i)
  assert.doesNotMatch(migration, /grant\s+(?:insert|update|all)\s+on\s+(?:table\s+)?public\.coaches\s+to\s+(?:anon|authenticated)/i)
})

test('Coach page only calls the no-argument owner RPC and refreshes after success', async () => {
  const html = await readFile('public/coach_profile_v2.html', 'utf8')

  assert.match(html, /id="activateCoachPanel"/)
  assert.match(html, /id="activateCoachBtn"[^>]*>Aktifkan Profil Jurulatih</)
  assert.match(html, /role\s*===\s*'coach'/)
  assert.match(html, /SB\.rpc\('create_my_coach_profile'\)/)
  assert.match(html, /await refresh\(\)/)
  assert.doesNotMatch(html, /from\(['"]coaches['"]\)\s*\.\s*(?:insert|upsert|update)/i)
})

test('Owner-scope SQL test proves foreign-owner direct INSERT and UPDATE are denied', async () => {
  const sqlTest = await readFile(sqlTestPath, 'utf8')

  assert.match(sqlTest, /request\.jwt\.claim\.sub/)
  assert.match(sqlTest, /public\.create_my_coach_profile\(\)/)
  assert.match(sqlTest, /set local role authenticated/i)
  assert.match(sqlTest, /insert into public\.coaches/i)
  assert.match(sqlTest, /update public\.coaches/i)
  assert.match(sqlTest, /when insufficient_privilege/i)
  assert.match(sqlTest, /rollback;/i)
})

test('HOME route still uses the public output directory and index entrypoint', async () => {
  const [configText, homeHtml] = await Promise.all([
    readFile('vercel.json', 'utf8'),
    readFile('public/index.html', 'utf8')
  ])
  const config = JSON.parse(configText)

  assert.equal(config.outputDirectory, 'public')
  assert.match(homeHtml, /<!doctype html>/i)
  assert.match(homeHtml, /<body[\s>]/i)
})
