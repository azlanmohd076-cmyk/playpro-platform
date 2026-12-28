import test from 'node:test'
import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'

test('login=1 opens the login pane and password reset has a dedicated redirect', async () => {
  const html = await readFile('public/index.html', 'utf8')
  assert.match(html, /params\.get\('login'\)\s*===\s*'1'/)
  assert.match(html, /showLogin\(\)/)
  assert.match(html, /resetPasswordForEmail\(em,[\s\S]*?playProAuthRedirect\('\/auth-recovery\.html'\)/)
  assert.match(html, /playProAuthRedirect\(pathname='\/'\)/)
})

test('Google OAuth login does not require a signup role or force a sign-out', async () => {
  const html = await readFile('public/index.html', 'utf8')
  assert.match(html, /onclick="doGoogleLogin\('login'\)"/)
  assert.match(html, /onclick="doGoogleLogin\('signup'\)"/)
  const start = html.indexOf("async function doGoogleLogin(mode='login')")
  const end = html.indexOf('async function doFacebookLogin()', start)
  assert.ok(start >= 0 && end > start)
  const google = html.slice(start, end)
  assert.match(google, /provider:'google'/)
  assert.match(google, /playProAuthRedirect\('\/'\)/)
  assert.doesNotMatch(google, /signOut\(/)
  assert.match(google, /if\(isSignup\)/)
})

test('email/password login catches thrown errors and always restores the button', async () => {
  const html = await readFile('public/index.html', 'utf8')
  const start = html.indexOf('async function doLogin(){')
  const end = html.indexOf('async function doForgot()', start)
  assert.ok(start >= 0 && end > start)
  const login = html.slice(start, end)
  assert.match(login, /try\s*\{/)
  assert.match(login, /catch\(error\)/)
  assert.match(login, /finally\s*\{/)
  assert.match(login, /playProAuthErrorText\(error,'login'\)/)
})

test('password recovery page handles PASSWORD_RECOVERY and calls updateUser', async () => {
  const page = await readFile('public/auth-recovery.html', 'utf8')
  assert.match(page, /event==='PASSWORD_RECOVERY'/)
  assert.match(page, /client\.auth\.updateUser\(\{password\}\)/)
  assert.match(page, /auth\.getSession\(\)/)
  assert.match(page, /login=1&password=updated/)
})

test('Vercel exposes /login and HOME remains the static root', async () => {
  const config = JSON.parse(await readFile('vercel.json', 'utf8'))
  assert.equal(config.outputDirectory, 'public')
  assert.ok(config.rewrites.some(r=>r.source==='/login'&&r.destination==='/?login=1'))
  const html = await readFile('public/index.html','utf8')
  assert.match(html,/<!DOCTYPE html>/i)
})

test('missing Supabase SDK returns explicit errors instead of fake auth success', async () => {
  const client = await readFile('public/js/supabase.js', 'utf8')
  assert.match(client, /client_not_ready/)
  assert.ok(client.includes('signInWithOAuth: async () => ({ data: { url: null }, error: clientUnavailable() })'))
  assert.ok(client.includes('resetPasswordForEmail: async () => ({ data: null, error: clientUnavailable() })'))
})

test('Auth provider and recovery errors expose actionable guidance', async () => {
  const html = await readFile('public/index.html', 'utf8')
  assert.match(html, /provider is not enabled/)
  assert.match(html, /Google Client ID dan Client Secret/)
  assert.match(html, /SMTP Settings/)
  assert.match(html, /over_request_rate_limit/)
  assert.match(html, /invalid_credentials/)
})
