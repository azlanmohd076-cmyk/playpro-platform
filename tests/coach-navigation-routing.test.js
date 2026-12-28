import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const [homeHtml, coachHtml] = await Promise.all([
  readFile(new URL('../public/index.html', import.meta.url), 'utf8'),
  readFile(new URL('../public/coach_profile_v2.html', import.meta.url), 'utf8')
]);

function makeRouteHarness(role, pendingRole = '') {
  const assigned = [];
  const storage = new Map();
  if (pendingRole) {
    storage.set('playpro_pending_signup_role', pendingRole);
    storage.set('playpro_pending_signup_role_at', String(Date.now() - 1000));
  }
  const sessionStorage = {
    getItem(key) { return storage.has(key) ? storage.get(key) : null; },
    removeItem(key) { storage.delete(key); }
  };
  const query = {
    select() { return this; },
    eq() { return this; },
    async maybeSingle() { return { data: { id: 'profile-1', role }, error: null }; }
  };
  const window = {
    SB: { from(table) { assert.equal(table, 'profiles'); return query; } },
    location: { pathname: '/', assign(path) { assigned.push(path); } }
  };
  const match = homeHtml.match(/async function routeAuthenticatedUser\(user\)\s*\{[\s\S]*?\n\}\n\nasync function init/);
  assert.ok(match, 'routeAuthenticatedUser() exists in HOME');
  const source = match[0].replace(/\n\nasync function init$/, '');
  const routeAuthenticatedUser = new Function(
    'window', 'sessionStorage', 'showOnboarding',
    `return (${source});`
  )(window, sessionStorage, () => assigned.push('onboarding'));
  return { routeAuthenticatedUser, assigned };
}

for (const role of ['coach', 'club_owner', 'club_admin', 'organizer']) {
  test(`existing ${role} account stays on HOME when HOME is requested`, async () => {
    const harness = makeRouteHarness(role);
    await harness.routeAuthenticatedUser({ id: 'user-1' });
    assert.deepEqual(harness.assigned, []);
  });
}

test('an explicit Coach role selected during signup may still open Coach Profile', async () => {
  const harness = makeRouteHarness('coach', 'coach');
  await harness.routeAuthenticatedUser({ id: 'new-user' });
  assert.deepEqual(harness.assigned, ['/coach_profile_v2.html']);
});

test('Coach Google OAuth returns to HOME, not the current profile pathname', () => {
  assert.match(
    coachHtml,
    /options:\{redirectTo:location\.origin\+'\/'\}/,
    'Coach page OAuth callback targets the origin root'
  );
});

test('Coach navigation links point to HOME, PLAYER, and CLUB routes', () => {
  assert.match(coachHtml, /<a href="\/">HOME<\/a>/);
  assert.match(coachHtml, /<a href="\/player_profile\.html">PLAYER<\/a>/);
  assert.match(coachHtml, /<a href="\/club\.html">CLUB<\/a>/);
  assert.match(coachHtml, /<a class="button" href="\/">Kembali ke HOME<\/a>/);
});

test('HOME Google OAuth callback is rooted at the current deployment origin', () => {
  assert.match(
    homeHtml,
    /function playProAuthRedirect\(pathname='\/'\)\s*\{\s*const target=new URL\(pathname,window\.location\.origin\);\s*if\(target\.origin!==window\.location\.origin\) throw new Error\('URL pulang auth tidak sah\.'\);\s*return target\.href;\s*\}/
  );

  const start = homeHtml.indexOf("async function doGoogleLogin(mode='login')");
  const end = homeHtml.indexOf('async function doFacebookLogin()', start);
  assert.ok(start >= 0 && end > start);
  const google = homeHtml.slice(start, end);
  assert.match(google, /provider:'google'/);
  assert.match(google, /redirectTo:playProAuthRedirect\('\/'\)/);
});
