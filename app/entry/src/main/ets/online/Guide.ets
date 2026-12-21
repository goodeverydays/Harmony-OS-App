import { GuideResult, price } from './Models'

export class GuidePresentation {
  title: string
  description: string
  tone: string
  showRows: boolean
  filters: string

  constructor(title: string = '', description: string = '', tone: string = 'neutral',
    showRows: boolean = false, filters: string = '') {
    this.title = title
    this.description = description
    this.tone = tone
    this.showRows = showRows
    this.filters = filters
  }
}

// 依据 e51631a 的结果契约，选择意图与结果来源分开；旧版 semantic 不证明 AI 选品。
export function guideState(ai: boolean, mode: string, state: string | undefined,
  ranking: string | undefined, count: number): string {
  if (count < 0) { return ai ? 'ai_unavailable' : 'rules_unavailable' }
  if (!ai) {
    return mode === 'rules' && (state === undefined || state === 'rules_selected') &&
      (ranking === undefined || ranking === 'rules') ? 'rules_selected' : 'rules_unavailable'
  }
  if (mode === 'semantic' && ranking === 'ai') {
    if (count > 0 && (state === 'ai_matches' || state === undefined)) { return 'ai_matches' }
    if (count === 0 && state === 'ai_no_match') { return 'ai_no_match' }
  }
  if (state === 'ai_insufficient_evidence') { return state }
  if (mode === 'semantic' && state === undefined && ranking === undefined) { return 'legacy_semantic' }
  return 'ai_unavailable'
}

export function unavailableGuide(ai: boolean, retry: number = 0, throttled: boolean = false): GuidePresentation {
  if (!ai) {
    return new GuidePresentation('条件筛选暂不可用', '请稍后手动重试。', 'notice')
  }
  const bounded = Number.isSafeInteger(retry) && retry > 0 ? Math.min(retry, 86400) : 0
  const next = bounded > 0 ? '请等待 ' + bounded + ' 秒后手动重试，也可按条件筛选。' :
    '可以稍后手动重试，或按条件筛选。'
  return new GuidePresentation(throttled ? 'AI 请求频繁，暂不可用' : 'AI 暂不可用', next, 'notice')
}

export function presentGuide(ai: boolean, result: GuideResult): GuidePresentation {
  // 按缺失列表与确认为空分别处理，不能把异常响应当作 AI 无匹配。
  const count = result && Array.isArray(result.products) ? result.products.length : -1
  if (count < 0) { return unavailableGuide(ai) }
  const state = guideState(ai, result.mode, result.guide_state, result.ranking_source, count)
  if (state === 'ai_matches' || state === 'rules_selected') {
    const labels: string[] = []
    const bound = result.filters
    if (bound) {
      if (Number.isSafeInteger(bound.max_cents) && bound.max_cents > 0) { labels.push('预算 ≤ ' + price(bound.max_cents)) }
      if (typeof bound.category === 'string' && bound.category) { labels.push('品类：' + bound.category) }
      if (bound.cheapest === true) { labels.push('低价优先') }
    }
    if (state === 'ai_matches') {
      return new GuidePresentation('AI推荐 · 有货商品', '', 'ai', true, labels.join(' · '))
    }
    return new GuidePresentation(count ? '按条件筛选（非AI）· 有货商品' : '按条件筛选（非AI）· 暂无符合条件的商品',
      count ? '' : '可以放宽预算或关键词。', 'neutral', true, labels.join(' · '))
  }
  if (state === 'ai_no_match') {
    return new GuidePresentation('AI未找到可确认的商品', '请尝试调整条件。')
  }
  if (state === 'ai_insufficient_evidence') {
    return new GuidePresentation('可用商品或推荐依据不足', '请补充商品名称、型号或所需规格。', 'notice')
  }
  if (state === 'legacy_semantic') {
    return new GuidePresentation('旧版语义匹配，未确认 AI 推荐', '可按条件筛选查看商品。', 'notice')
  }
  // AI 降级的商品不自动显示，只有用户亲自点规则按钮后才展示规则结果。
  return unavailableGuide(ai, result.retry_after_seconds)
}
