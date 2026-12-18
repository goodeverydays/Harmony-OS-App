// Defensive client ceiling for server-provided retry delays.
const MAX_RETRY_SECONDS: number = 86400

export function retrySeconds(value: number): number {
  return Number.isSafeInteger(value) && value > 0 ? Math.min(value, MAX_RETRY_SECONDS) : 0
}

function headerSeconds(value: string, now: number): number {
  if (typeof value !== 'string' || value.length > 128) { return 0 }
  const text = value.trim()
  if (/^[0-9]+$/.test(text)) { return retrySeconds(Number(text)) }
  if (text.length !== 29) { return 0 }
  const at = Date.parse(text)
  if (!Number.isFinite(at) || new Date(at).toUTCString() !== text) { return 0 }
  return retrySeconds(Math.ceil((at - now) / 1000))
}

export function retryHeader(headers: Object, now: number = Date.now()): number {
  if (!headers || typeof headers !== 'object') { return 0 }
  const fields = headers as Record<string, string | string[]>
  let delay = 0
  for (const key of Object.keys(fields)) {
    if (key.toLowerCase() !== 'retry-after') { continue }
    const raw = fields[key]
    if (typeof raw === 'string') { delay = Math.max(delay, headerSeconds(raw, now)) }
    else if (Array.isArray(raw)) {
      for (const item of raw) { delay = Math.max(delay, headerSeconds(item, now)) }
    }
  }
  return delay
}

export class GuideGate {
  busy: boolean = false
  until: number = 0

  allows(ai: boolean, now: number = Date.now()): boolean {
    return !this.busy && (!ai || now >= this.until)
  }

  start(ai: boolean, now: number = Date.now()): boolean {
    if (!this.allows(ai, now)) { return false }
    this.busy = true
    if (ai) { this.until = now + 10250 }
    return true
  }

  finish(ai: boolean, retry: number, now: number = Date.now()): void {
    if (ai) { this.until = Math.max(this.until, now + retrySeconds(retry) * 1000) }
    this.busy = false
  }
}

// Missing legacy state never establishes a successful empty AI selection.
export function guideState(ai: boolean, mode: string, state: string | undefined,
  ranking: string | undefined, count: number): string {
  // A rules fallback must never be presented as a valid model result.
  if (!ai) {
    return mode === 'rules' && (state === undefined || state === 'rules_selected') ?
      'rules_selected' : 'rules_unavailable'
  }
  if (mode === 'semantic' && ranking === 'ai') {
    if (count > 0 && (state === 'ai_matches' || state === undefined)) { return 'ai_matches' }
    if (state === 'ai_no_match' && count === 0) { return state }
  }
  if (state === 'ai_insufficient_evidence') { return state }
  return 'ai_unavailable'
}
