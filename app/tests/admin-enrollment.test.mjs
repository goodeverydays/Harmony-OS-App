// Exercise the actual page handlers and HTTP adapter with an in-memory transport.
// The selected build origins are synthetic; this suite opens no sockets or mailboxes.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { registerHooks, stripTypeScriptTypes } from 'node:module'
import { after, test } from 'node:test'

const src = new URL('../entry/src/main/ets/', import.meta.url)
const pageFile = new URL('pages/OnlinePage.ets', src)
const configFile = new URL('online/BackendConfig.ets', src)
const publicOrigin = 'https://mall-public.example.test'
const privateOrigin = 'https://mall-managed.example.test:18443'
const fixtures = new Map()

function withoutLayout(source) {
  return source.replace(/^  (?:@Builder\n  [^\n]+|build\(\) \{)\n[\s\S]*?^  \}$/gm, '')
    .replace(/@(Entry|Component|Observed|State|ObjectLink|Prop)\b/g, '')
    .replace(/^struct OnlinePage/m, 'export class OnlinePage')
    .replace(/export struct /g, 'export class ')
    // GuideQuery is an ArkTS interface imported without an explicit type qualifier.
    .replace(/(^import \{\s*)GuideQuery,\s*/gm, '$1')
    .replace('new Scroller()', 'null')
}

function tagged(url) {
  if (!url?.startsWith(src.href)) return null
  const key = new URL(url).searchParams.get('enrollment-fixture')
  return fixtures.has(key) ? key : null
}

function moduleSource(source) {
  return { url: 'data:text/javascript,' + encodeURIComponent(source), shortCircuit: true }
}

globalThis.mallEnrollmentFixtures = fixtures
const hooks = registerHooks({
  resolve(specifier, context, next) {
    const key = tagged(context.parentURL)
    if (!key) return next(specifier, context)
    if (specifier === '@kit.NetworkKit') {
      return moduleSource('export const http=globalThis.mallEnrollmentFixtures.get(' + JSON.stringify(key) + ').http')
    }
    if (specifier === '@kit.ArkTS') {
      return moduleSource('export const util={}; export const url={URL:{parseURL:value=>new URL(value)}}')
    }
    if (specifier.startsWith('.')) {
      const url = new URL(specifier + '.ets', context.parentURL)
      url.searchParams.set('enrollment-fixture', key)
      return next(url.href, context)
    }
    return next(specifier, context)
  },
  load(url, context, next) {
    const key = tagged(url)
    if (!key) return next(url, context)
    const file = new URL(url)
    file.search = ''
    if (file.href === configFile.href) {
      const { origin, allowed } = fixtures.get(key)
      const values = {
        BACKEND_ORIGIN: origin, PUBLIC_PILOT_ORIGIN: publicOrigin,
        BACKEND_ADMIN_SIGNUP_ORIGIN: allowed, BACKEND_CA_PEM: '', BACKEND_SEMANTIC_ENABLED: false
      }
      return { format: 'module', shortCircuit: true,
        source: Object.entries(values).map(([name, value]) => 'export const ' + name + '=' + JSON.stringify(value)).join('\n') }
    }
    return { format: 'module', shortCircuit: true,
      source: stripTypeScriptTypes(withoutLayout(readFileSync(file, 'utf8'))) }
  }
})
after(() => {
  hooks.deregister()
  for (const fixture of fixtures.values()) assert.equal(fixture.activeRequests, 0)
  delete globalThis.mallEnrollmentFixtures
})

async function fixture(origin = publicOrigin, allowed = '') {
  const key = String(fixtures.size + 1)
  const state = { origin, allowed, requests: [], activeRequests: 0 }
  state.http = {
    RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE' }, HttpDataType: { STRING: 1 },
    createHttp() {
      state.activeRequests++
      return {
        async request(absolute, options) {
          const url = new URL(absolute)
          const path = url.pathname
          state.requests.push({ path, method: options.method, authorization: options.header.Authorization,
            body: options.extraData ? JSON.parse(options.extraData) : undefined })
          if (/\/codes$/.test(path)) return { responseCode: 202, result: '' }
          if (/\/register$/.test(path)) return { responseCode: 201, result: '' }
          if (path.endsWith('/auth/admin/login')) {
            return { responseCode: 200, result: '{"role":"admin","access_token":"fixture-token"}' }
          }
          if (path.endsWith('/admin/me')) {
            return { responseCode: 200, result: '{"role":"admin","id":42,"status":"active"}' }
          }
          return { responseCode: 500, result: '{"error":"unexpected_fixture_path"}' }
        },
        destroy() { state.activeRequests-- }
      }
    }
  }
  fixtures.set(key, state)
  const taggedPage = new URL(pageFile)
  taggedPage.searchParams.set('enrollment-fixture', key)
  const { OnlinePage } = await import(taggedPage.href)
  const page = new OnlinePage()
  let pending
  const run = page.ui.run.bind(page.ui)
  page.ui.run = task => pending = run(task)
  return { page, requests: state.requests, async click(handler) {
    pending = undefined
    page[handler]()
    assert.ok(pending instanceof Promise)
    await pending
  } }
}

test('public build exposes the invitation entry but never sends administrator enrollment requests', async () => {
  assert.match(readFileSync(configFile, 'utf8'), /export const BACKEND_ADMIN_SIGNUP_ORIGIN: string = ''/)
  assert.match(readFileSync(pageFile, 'utf8'), /Button\(this\.signupActionLabel\(\)\)[\s\S]*?\.onClick\(\(\) => this\.toggleSignup\(\)\)/)
  const { page, requests, click } = await fixture()
  page.choose('admin')
  assert.equal(page.signupActionLabel(), '管理员邀请码注册')
  page.toggleSignup()
  assert.equal(page.signup, false)
  assert.match(page.ui.notice, /受限入口/)
  // Guard the actions independently of presentation, too.
  page.signup = true
  page.invite = 'fixture-invite'
  await click('send')
  await click('submit')
  assert.deepEqual(requests, [])
})

test('misconfigured, non-HTTPS and equivalent public origins stay closed', async () => {
  for (const [active, allowed] of [
    [privateOrigin, 'https://other-managed.example.test:18443'],
    [privateOrigin, 'http://mall-managed.example.test:18443'],
    ['https://MALL-PUBLIC.example.test:00443/', publicOrigin],
    [privateOrigin, 'https://mall-managed.example.test:18443/register']
  ]) {
    const { page, requests } = await fixture(active, allowed)
    page.choose('admin')
    page.toggleSignup()
    assert.equal(page.signup, false)
    assert.match(page.ui.notice, /受限入口/)
    assert.deepEqual(requests, [])
  }
})

test('restricted enrollment checks invite locally, uses role paths, and returns to login', async () => {
  const { page, requests, click } = await fixture(privateOrigin + '/', privateOrigin)
  page.choose('admin')
  page.toggleSignup()
  assert.equal(page.signup, true)
  assert.equal(page.signupActionLabel(), '已有账号，去登录')
  page.email = '  admin@example.test '
  page.password = 'fixture-password'
  page.code = ' 123456 '
  page.invite = '  '
  await click('send')
  await click('submit')
  assert.match(page.ui.notice, /先输入.*邀请码/)
  assert.deepEqual(requests, [])
  page.invite = ' fixture-invite '
  await click('send')
  await click('submit')
  assert.deepEqual(requests.map(r => [r.method, r.path]), [
    ['POST', '/api/v1/auth/admin/codes'], ['POST', '/api/v1/auth/admin/register']
  ])
  assert.deepEqual(requests[0].body, { email: 'admin@example.test' })
  assert.deepEqual(requests[1].body, { email: 'admin@example.test', password: 'fixture-password',
    code: '123456', invite: 'fixture-invite' })
  assert.equal(page.signup, false)
  assert.deepEqual([page.password, page.code, page.invite], ['', '', ''])
  assert.match(page.ui.notice, /注册成功/)
})

test('administrator login still works on public and role changes clear private form state', async () => {
  const existing = await fixture()
  existing.page.choose('admin')
  existing.page.email = 'admin@example.test'
  existing.page.password = 'fixture-password'
  await existing.click('submit')
  assert.deepEqual(existing.requests.map(r => [r.method, r.path]), [
    ['POST', '/api/v1/auth/admin/login'], ['GET', '/api/v1/admin/me']
  ])
  assert.equal(existing.requests[1].authorization, 'Bearer fixture-token')
  assert.equal(existing.page.ui.role, 'admin')
  const { page } = await fixture(privateOrigin, privateOrigin)
  page.choose('admin')
  page.toggleSignup()
  page.email = 'admin@example.test'
  page.password = 'fixture-password'
  page.code = '123456'
  page.invite = 'fixture-invite'
  page.choose('buyer')
  assert.equal(page.signup, false)
  assert.deepEqual([page.email, page.password, page.code, page.invite], ['', '', '', ''])
  page.toggleSignup()
  assert.equal(page.signup, true)
  page.choose('seller')
  assert.equal(page.signup, true)
  page.choose('admin')
  assert.equal(page.signup, false)
})

test('buyer and seller retain ordinary code and registration routes without an invite', async () => {
  for (const role of ['buyer', 'seller']) {
    const { page, requests, click } = await fixture()
    page.choose(role)
    assert.equal(page.signupActionLabel(), '创建账号')
    page.toggleSignup()
    page.email = role + '@example.test'
    page.password = 'fixture-password'
    page.code = '123456'
    await click('send')
    await click('submit')
    assert.deepEqual(requests.map(r => r.path), ['/api/v1/auth/' + role + '/codes', '/api/v1/auth/' + role + '/register'])
    assert.equal('invite' in requests[1].body, false)
    assert.equal(page.signup, false)
  }
})
