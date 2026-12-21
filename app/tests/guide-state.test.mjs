// Runs the authored Catalog handler, Screen and HTTP wrapper without ArkUI or sockets.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { registerHooks, stripTypeScriptTypes } from 'node:module'
import { after, test } from 'node:test'

const root = new URL('../entry/src/main/ets/online/', import.meta.url)
const isApp = url => url?.startsWith(root.href)
const config = new URL('BackendConfig.ets', root)
const origin = 'https://guide-fixture.example.test'
let active = 0
let requests = []
let reply = async () => { throw new Error('fixture not configured') }

globalThis.mallGuideFixture = {
  RequestMethod: { GET: 'GET', POST: 'POST', PUT: 'PUT', DELETE: 'DELETE' },
  HttpDataType: { STRING: 1 },
  createHttp() {
    active++
    return {
      async request(url, options) {
        assert.equal(url, origin + '/api/v1/buyer/guide')
        assert.equal(options.method, 'POST')
        requests.push(JSON.parse(options.extraData))
        const [responseCode, payload] = await reply()
        return { responseCode, result: JSON.stringify(payload) }
      },
      destroy() { active-- }
    }
  }
}
const hooks = registerHooks({
  resolve(specifier, context, next) {
    if (!isApp(context.parentURL)) return next(specifier, context)
    if (specifier === '@kit.NetworkKit') {
      return { url: 'data:text/javascript,export const http=globalThis.mallGuideFixture', shortCircuit: true }
    }
    if (specifier.startsWith('.')) return next(new URL(specifier + '.ets', context.parentURL).href, context)
    return next(specifier, context)
  },
  load(url, context, next) {
    if (!isApp(url)) return next(url, context)
    if (url === config.href) {
      return { format: 'module', shortCircuit: true,
        source: 'export const BACKEND_ORIGIN=' + JSON.stringify(origin) +
          ';export const BACKEND_CA_PEM="";export const BACKEND_SEMANTIC_ENABLED=true' }
    }
    const src = readFileSync(new URL(url), 'utf8')
      .replace(/^  (?:@Builder\n  [^\n]+|build\(\) \{)\n[\s\S]*?^  \}$/gm, '')
      .replace(/@(Entry|Component|Observed|State|ObjectLink|Prop)\b/g, '')
      .replace(/export struct /g, 'export class ')
      .replace(/(^import \{\s*)GuideQuery,\s*/gm, '$1')
    return { format: 'module', shortCircuit: true, source: stripTypeScriptTypes(src) }
  }
})
after(() => {
  hooks.deregister()
  delete globalThis.mallGuideFixture
  assert.equal(active, 0)
})

const { Catalog } = await import(new URL('Catalog.ets', root))
const { Screen } = await import(new URL('Screen.ets', root))
const { guideState } = await import(new URL('Guide.ets', root))
const item = { id: 12, name: '合成帆布双肩包', category: '箱包', stock: 5, seller_id: 2, price_cents: 825 }
const filters = { keyword: '书包', max_cents: 1000, category: '箱包', cheapest: true }

function scenario() {
  requests = []
  const catalog = new Catalog()
  catalog.ui = new Screen()
  catalog.ui.role = 'buyer'
  catalog.ui.api.who = { role: 'buyer', status: 'active', id: 1 }
  catalog.ui.api.configure(origin)
  // Install a synthetic token after configure to exercise Client.request's real 401 cleanup.
  catalog.ui.api.token = 'fixture-only-token'
  catalog.guideOn = true
  catalog.guideText = '书包'
  catalog.guideCategory = '箱包'
  catalog.guideBudget = '10'
  catalog.guideCheapest = true
  let task
  const run = catalog.ui.run.bind(catalog.ui)
  catalog.ui.run = callback => task = run(callback)
  return { catalog, submit(ai, payload, status = 200) {
    task = undefined
    reply = async () => [status, payload]
    catalog.filterGuide(ai)
    assert.ok(task instanceof Promise)
    return task
  } }
}

test('AI match requires provenance; handler sends one explicit AI request and displays verified rows', async () => {
  const src = readFileSync(new URL('Catalog.ets', root), 'utf8')
  assert.match(src, /label: 'AI 推荐', execute: \(\) => this\.filterGuide\(true\)/)
  assert.match(src, /label: '按条件筛选（非AI）',[^\n]+execute: \(\) => this\.filterGuide\(false\)/)
  const { catalog, submit } = scenario()
  const complete = submit(true, { mode: 'semantic', ranking_source: 'ai', guide_state: 'ai_matches', products: [item], filters })
  assert.equal(catalog.guidePending, true)
  await complete
  assert.deepEqual(requests, [{ query: '书包', category: '箱包', budget: '10', cheapest: true, semantic: true }])
  assert.equal(catalog.guidePending, false)
  assert.equal(catalog.guideOutcome.title, 'AI推荐 · 有货商品')
  assert.deepEqual(catalog.guideRows, [item])
  assert.match(catalog.guideOutcome.filters, /预算.*10\.00/)
  assert.doesNotMatch(catalog.guideOutcome.filters, /书包/)
})

test('AI no-match is explicit and is not inferred from missing, malformed or contradictory results', async () => {
  const { catalog, submit } = scenario()
  const empty = { mode: 'semantic', ranking_source: 'ai', guide_state: 'ai_no_match' }
  await submit(true, { ...empty, products: [] })
  assert.match(catalog.guideOutcome.title, /AI未找到/)
  assert.deepEqual(catalog.guideRows, [])
  for (const payload of [empty, { ...empty, products: [item] }, { ...empty, mode: 'rules', products: [] },
    { mode: 'semantic', ranking_source: 'ai', products: [] }, null]) {
    await submit(true, payload)
    assert.match(catalog.guideOutcome.title, /AI 暂不可用/)
    assert.deepEqual(catalog.guideRows, [])
  }
})

test('insufficient evidence, AI fallback and old semantic responses never render unverified rows', async () => {
  const { catalog, submit } = scenario()
  await submit(true, { mode: 'rules', guide_state: 'ai_insufficient_evidence', ranking_source: 'evidence', products: [item] })
  assert.match(catalog.guideOutcome.title, /依据不足/)
  await submit(true, { mode: 'rules', guide_state: 'ai_unavailable', ranking_source: 'rules',
    retry_after_seconds: 19, products: [item] })
  assert.match(catalog.guideOutcome.title, /AI 暂不可用/)
  assert.match(catalog.guideOutcome.description, /19 秒/)
  assert.deepEqual(catalog.guideRows, [])
  await submit(true, { mode: 'semantic', products: [item] })
  assert.match(catalog.guideOutcome.title, /旧版语义匹配/)
  assert.deepEqual(catalog.guideRows, [])
  await submit(true, { mode: 'rules', products: [] })
  assert.match(catalog.guideOutcome.title, /AI 暂不可用/)
  assert.deepEqual(requests.map(r => r.semantic), [true, true, true, true])
})

test('explicit non-AI filtering works with old and new response shapes', async () => {
  const { catalog, submit } = scenario()
  await submit(false, { mode: 'rules', products: [item], filters })
  assert.match(catalog.guideOutcome.title, /非AI/)
  assert.deepEqual(catalog.guideRows, [item])
  await submit(false, { mode: 'rules', guide_state: 'rules_selected', ranking_source: 'rules', products: [], filters })
  assert.match(catalog.guideOutcome.title, /暂无符合条件/)
  assert.deepEqual(catalog.guideRows, [])
  assert.deepEqual(requests.map(r => r.semantic), [false, false])
  assert.equal(guideState(false, 'rules', 'rules_selected', 'ai', 1), 'rules_unavailable')
  assert.equal(guideState(true, 'semantic', undefined, 'ai', 1), 'ai_matches')
})

test('HTTP failures do not auto retry; revoked sessions still leave buyer workspace', async () => {
  const { catalog, submit } = scenario()
  await submit(true, { error: 'rate_limited' }, 429)
  assert.match(catalog.guideOutcome.title, /请求频繁/)
  assert.equal(requests.length, 1)
  await submit(false, { error: 'invalid' }, 400)
  assert.match(catalog.ui.notice, /提交未通过/)
  await submit(true, { error: 'invalid_credentials' }, 401)
  assert.match(catalog.ui.notice, /重新登录/)
  assert.equal(catalog.ui.api.who.id, 0)
  assert.equal(catalog.ui.role, '')
  assert.equal(requests.length, 3)
})
