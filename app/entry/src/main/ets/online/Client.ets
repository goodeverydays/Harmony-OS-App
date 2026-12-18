import { BACKEND_CA_PEM, BACKEND_ORIGIN } from './BackendConfig'
import { http } from '@kit.NetworkKit'
import { retryHeader, retrySeconds } from './Guide'

export class Identity {
  id: number = 0
  role: string = ''
  email: string = ''
  status: string = ''
}

interface Grant {
  role: string
  access_token: string
}

interface CodeRequest { email: string }
interface LoginRequest { email: string; password: string }
interface RegisterRequest { email: string; password: string; code: string; invite?: string }

interface Failure {
  error: string
  retry_after_seconds: number
}

export class ApiError extends Error {
  status: number
  code: string
  retryAfterSeconds: number = 0

  constructor(status: number, code: string) {
    super(code)
    this.status = status
    this.code = code
  }
}

export function endpoint(origin: string): string {
  const clean = origin.trim().replace(/\/$/, '')
  if (!/^https:\/\/[a-zA-Z0-9.-]+(:[0-9]{1,5})?$/.test(clean)) {
    throw new ApiError(0, 'origin')
  }
  return clean + '/api/v1'
}

export function explain(e: Error): string {
  if (!(e instanceof ApiError)) { return '连接或响应异常，请核对 HTTPS 地址和证书' }
  if (e.code === 'origin') { return '服务地址配置错误，请联系维护者' }
  if (e.code === 'cart_changed') { return '购物车已变化。刷新后重新确认商品和金额' }
  if (e.code === 'recheckout_required') { return '订单已关闭，未付款。请重新选择商品结算' }
  if (e.code === 'queue_full') { return '排队已满，暂未接单' }
  if (e.code === 'selection') { return '请检查勾选、库存和收货地址' }
  if (e.code === 'input') { return '请核对输入的编号、金额和必填项' }
  if (e.code === 'changed') { return '身份已切换，请重新登录' }
  if (e.status === 401) { return '登录信息无效或会话已结束，请重新登录' }
  if (e.status === 403) { return '当前身份无权执行此操作' }
  if (e.status === 404) { return '记录不存在或不可用' }
  if (e.status === 409) { return '记录已变化或操作重复，请刷新后确认' }
  if (e.status === 429) { return '请求频繁，请稍后重试' }
  if (e.status === 400) { return '提交未通过，请检查输入内容' }
  return '服务暂时不可用。请先查询结果，再决定是否重试'
}

// A client belongs to a single foreground session. No persisted token or
// automatic retries of writes. The origin is fixed for the session lifetime.
export class Client {
  private base: string = ''
  private token: string = ''
  private generation: number = 0
  who: Identity = new Identity()
  onClear: () => void = () => {}

  get sessionGeneration(): number { return this.generation }
  protected advanceSession(): number { return ++this.generation }

  configure(origin: string): void {
    if (this.token !== '') { throw new ApiError(0, 'changed') }
    this.base = endpoint(origin)
    this.advanceSession()
  }

  private clear(): void {
    this.token = ''
    this.who = new Identity()
    this.advanceSession()
    this.onClear()
  }

  async request<T>(method: string, path: string, body: string = '', key: string = ''): Promise<T> {
    const generation = this.generation
    if (!this.base || !path.startsWith('/')) { throw new ApiError(0, 'origin') }
    const headers: Record<string, string> = { 'Content-Type': 'application/json' }
    if (this.token) { headers['Authorization'] = 'Bearer ' + this.token }
    if (key) { headers['Idempotency-Key'] = key }
    let verb = http.RequestMethod.GET
    if (method === 'POST') { verb = http.RequestMethod.POST }
    else if (method === 'PUT') { verb = http.RequestMethod.PUT }
    else if (method === 'DELETE') { verb = http.RequestMethod.DELETE }
    else if (method !== 'GET') { throw new ApiError(0, 'input') }
    const options: http.HttpRequestOptions = {
      method: verb, header: headers, expectDataType: http.HttpDataType.STRING,
      usingCache: false, connectTimeout: 5000, readTimeout: 10000
    }
    if (BACKEND_CA_PEM && this.base === endpoint(BACKEND_ORIGIN)) { options.caData = BACKEND_CA_PEM }
    if (body.length > 0) { options.extraData = body }
    const transport = http.createHttp()
    try {
      const response = await transport.request(this.base + path, options)
      if (generation !== this.generation) { throw new ApiError(0, 'changed') }
      const status = response.responseCode
      if (status === 401 && this.token) { this.clear() }
      const text = typeof response.result === 'string' ? response.result : ''
      if (status < 200 || status >= 300) {
        if (path === '/buyer/guide') {
          const failure = new ApiError(status, 'guide')
          if (status === 429) {
            let seconds = 0
            try { seconds = retrySeconds((JSON.parse(text) as Failure).retry_after_seconds) } catch (_) {}
            failure.retryAfterSeconds = Math.max(seconds, retryHeader(response.header))
          }
          throw failure
        }
        let reason = ''
        try { reason = (JSON.parse(text) as Failure).error } catch (_) { reason = 'response' }
        throw new ApiError(status, reason)
      }
      return JSON.parse(text || '{}') as T
    } finally {
      transport.destroy()
    }
  }

  private authPath(role: string, action: string): string {
    if (this.token || !['buyer', 'seller', 'admin'].includes(role)) { throw new ApiError(0, 'changed') }
    return '/auth/' + role + '/' + action
  }

  async sendCode(role: string, email: string): Promise<void> {
    const body: CodeRequest = { email: email.trim() }
    await this.request<void>('POST', this.authPath(role, 'codes'), JSON.stringify(body))
  }

  async register(role: string, email: string, password: string, code: string, invite: string): Promise<void> {
    if (role === 'admin' && !invite.trim()) { throw new ApiError(0, 'input') }
    const body: RegisterRequest = { email: email.trim(), password: password, code: code.trim() }
    if (role === 'admin') { body.invite = invite.trim() }
    await this.request<void>('POST', this.authPath(role, 'register'), JSON.stringify(body))
  }

  async login(role: string, email: string, password: string): Promise<Identity> {
    const body: LoginRequest = { email: email.trim(), password: password }
    const grant = await this.request<Grant>('POST', this.authPath(role, 'login'), JSON.stringify(body))
    if (role !== grant.role || !grant.access_token) { throw new ApiError(401, 'identity') }
    this.token = grant.access_token
    const generation = this.advanceSession()
    try {
      const me = await this.request<Identity>('GET', '/' + role + '/me')
      if (me.role !== role || me.status !== 'active' || !me.id) { throw new ApiError(401, 'identity') }
      this.who = me
      return me
    } catch (e) {
      if (generation === this.generation) { this.clear() }
      throw (e instanceof Error ? e : new Error('request failed'))
    }
  }

  async logout(): Promise<void> {
    const generation = this.generation
    try {
      if (this.token) { await this.request<void>('POST', '/logout') }
    } finally {
      if (generation === this.generation) { this.clear() }
    }
  }
}
