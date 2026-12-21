import { url } from '@kit.ArkTS'
import { BACKEND_ADMIN_SIGNUP_ORIGIN, PUBLIC_PILOT_ORIGIN } from './BackendConfig'
import { endpoint } from './Client'

export const ADMIN_SIGNUP_NOTICE: string = '公网版仅支持已有管理员登录。请向维护者获取用于邀请码注册的受限入口。'

function normalizedOrigin(origin: string): string {
  // 与真正请求使用相同的 HTTPS 源地址检查，再统一域名大小写和默认端口。
  try {
    return url.URL.parseURL(endpoint(origin)).origin
  } catch (_) {
    return ''
  }
}

export function canEnrollAdmin(origin: string): boolean {
  if (!BACKEND_ADMIN_SIGNUP_ORIGIN.trim()) { return false }
  const active = normalizedOrigin(origin)
  const publicTarget = normalizedOrigin(PUBLIC_PILOT_ORIGIN)
  const restricted = normalizedOrigin(BACKEND_ADMIN_SIGNUP_ORIGIN)
  // 无法解析或地址不匹配时，只保留登录和登记说明。
  return active !== '' && publicTarget !== '' && active !== publicTarget && active === restricted
}
