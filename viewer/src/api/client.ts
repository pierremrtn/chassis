// Client of the devtools server (chassis_devtools): REST for listings and
// snapshots, a WebSocket for live sessions. Same origin — in development,
// Vite proxies /api and /ws to the server on 9137.
import type { StaticMap } from '../model/graph'
import { parseStaticMap } from '../model/graph'
import { parseTrace, type ParsedTrace } from '../trace/parse'
import type { TraceEvent, TraceSession } from '../trace/types.gen'

export interface SessionSummary {
  id: string
  source: 'live' | 'file'
  live: boolean
  app?: string
  environment?: string
  device?: string
  platform?: string
  startedAt: string
  endedAt?: string
  eventCount: number
  durationUs: number
  fileName?: string
  path?: string
}

export interface Health {
  ok: boolean
  version: string
  protocol: number
  liveSessions: number
  recordings?: string | null
  /** Live sessions are written to `recordings`. */
  persist?: boolean
  /** What the server keeps: the newest `maxRecordings`, under `maxBytes`, for `days`. 0: no bound. */
  retention?: { days: number; maxRecordings: number; maxBytes: number }
}

export async function fetchHealth(): Promise<Health | null> {
  try {
    const res = await fetch('/api/health', { cache: 'no-store' })
    if (!res.ok) return null
    return (await res.json()) as Health
  } catch {
    return null
  }
}

export async function fetchSessions(): Promise<SessionSummary[]> {
  const res = await fetch('/api/sessions', { cache: 'no-store' })
  if (!res.ok) throw new Error(`GET /api/sessions → ${res.status}`)
  return (await res.json()) as SessionSummary[]
}

/** Deletes one recording (an ended session or a file) with its marks. */
export async function deleteSession(id: string): Promise<void> {
  const res = await fetch(`/api/sessions/${encodeURIComponent(id)}`, { method: 'DELETE' })
  if (!res.ok) throw new Error(`DELETE /api/sessions/${id} → ${res.status}`)
}

/** Deletes every recording but the live sessions'. Returns how many. */
export async function deleteRecordings(): Promise<number> {
  const res = await fetch('/api/sessions', { method: 'DELETE' })
  if (!res.ok) throw new Error(`DELETE /api/sessions → ${res.status}`)
  return ((await res.json()) as { deleted: number }).deleted
}

export async function fetchSessionTrace(id: string): Promise<ParsedTrace> {
  const res = await fetch(`/api/sessions/${encodeURIComponent(id)}`, { cache: 'no-store' })
  if (!res.ok) throw new Error(`GET /api/sessions/${id} → ${res.status}`)
  return parseTrace(await res.text())
}

export async function fetchStaticMap(): Promise<StaticMap | null> {
  try {
    const res = await fetch('/api/map', { cache: 'no-store' })
    if (!res.ok) return null
    return parseStaticMap(await res.json())
  } catch {
    return null
  }
}

// ── Live socket ─────────────────────────────────────────────────────────

export type SocketStatus = 'connecting' | 'open' | 'closed'

export type ServerMessage =
  | { type: 'hello'; protocol: number }
  | { type: 'sessions' }
  | { type: 'session-started'; session: SessionSummary }
  | { type: 'session-ended'; sessionId: string }
  | { type: 'session'; sessionId: string; live: boolean; header: TraceSession; eventCount: number }
  | { type: 'events'; sessionId: string; events: TraceEvent[] }
  | { type: 'error'; sessionId?: string; message: string }
  | { type: 'pong' }

export interface ViewerSocketHandlers {
  onStatus(status: SocketStatus): void
  onMessage(message: ServerMessage): void
}

/**
 * The `/ws/viewer` connection: reconnects with backoff, and re-issues the
 * current subscription on every (re)connection so a live session resumes
 * after the server restarts.
 */
export class ViewerSocket {
  private socket: WebSocket | null = null
  private timer: ReturnType<typeof setTimeout> | null = null
  private attempts = 0
  private closed = false
  private subscription: { sessionId: string; afterSeq: () => number } | null = null
  status: SocketStatus = 'closed'
  private readonly handlers: ViewerSocketHandlers

  constructor(handlers: ViewerSocketHandlers) {
    this.handlers = handlers
  }

  connect(): void {
    if (this.closed || this.socket) return
    const proto = location.protocol === 'https:' ? 'wss' : 'ws'
    const url = `${proto}://${location.host}/ws/viewer`
    this.setStatus('connecting')
    let socket: WebSocket
    try {
      socket = new WebSocket(url)
    } catch {
      this.scheduleReconnect()
      return
    }
    this.socket = socket
    socket.onopen = () => {
      this.attempts = 0
      this.setStatus('open')
      if (this.subscription) this.sendSubscribe()
    }
    socket.onmessage = (ev) => {
      let message: ServerMessage
      try {
        message = JSON.parse(String(ev.data)) as ServerMessage
      } catch {
        return
      }
      this.handlers.onMessage(message)
    }
    socket.onclose = () => {
      if (this.socket !== socket) return
      this.socket = null
      this.setStatus('closed')
      this.scheduleReconnect()
    }
    socket.onerror = () => {
      // onclose follows.
    }
  }

  /** Subscribe to a live session; `afterSeq` is read at every (re)subscription. */
  subscribe(sessionId: string, afterSeq: () => number): void {
    this.subscription = { sessionId, afterSeq }
    if (this.status === 'open') this.sendSubscribe()
  }

  unsubscribe(): void {
    const current = this.subscription
    this.subscription = null
    if (current && this.status === 'open') {
      this.send({ type: 'unsubscribe', sessionId: current.sessionId })
    }
  }

  close(): void {
    this.closed = true
    if (this.timer) clearTimeout(this.timer)
    this.socket?.close()
    this.socket = null
    this.setStatus('closed')
  }

  private sendSubscribe(): void {
    const sub = this.subscription
    if (!sub) return
    this.send({ type: 'subscribe', sessionId: sub.sessionId, afterSeq: sub.afterSeq() })
  }

  private send(message: Record<string, unknown>): void {
    if (this.socket?.readyState === WebSocket.OPEN) this.socket.send(JSON.stringify(message))
  }

  private setStatus(status: SocketStatus): void {
    if (this.status === status) return
    this.status = status
    this.handlers.onStatus(status)
  }

  private scheduleReconnect(): void {
    if (this.closed || this.timer) return
    const delay = Math.min(10_000, 500 * 2 ** Math.min(this.attempts, 5))
    this.attempts++
    this.timer = setTimeout(() => {
      this.timer = null
      this.connect()
    }, delay)
  }
}

/** Triggers a browser download of a text file. */
export function downloadText(name: string, text: string, type = 'application/json'): void {
  const blob = new Blob([text], { type })
  const url = URL.createObjectURL(blob)
  const a = document.createElement('a')
  a.href = url
  a.download = name
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(url), 1000)
}
