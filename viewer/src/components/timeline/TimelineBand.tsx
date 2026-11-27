import { Activity, Pause, Play, Radio, SkipBack, SkipForward, StepBack, StepForward, ZoomIn, ZoomOut } from 'lucide-react'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'

import { describeEvent } from '../../model/describe'
import { flowOfEvent, tracksOf, vmKey, type Flow, type SessionModel, type Track } from '../../model/session'
import { useStore } from '../../store/store'
import { formatClock, formatDuration, formatTick } from '../../trace/time'
import type { TraceEvent } from '../../trace/types.gen'
import { Band } from '../bands/Band'
import { FloatingTooltip, HelpContent } from '../help/HelpTip'
import { outcomeHelp, policyHelp, supersededHelp, type HelpInfo } from '../help/policyHelp'
import { changedFieldsOf, fieldsLabel, logDetail, stepLog } from '../events/logRows'
import { OverlayScrollbar } from '../scroll/OverlayScrollbar'
import './timeline.css'

const GUTTER = 224
const RULER_H = 26
// A row is as tall as its content: one lane per concurrent watch, one per
// concurrent run/read, a badge row when a policy had something to say, and
// a mark row for state changes and sent events.
const PAD_Y = 6
const LANE_H = 18
const LANE_GAP = 3
const BADGE_H = 15
const MARK_H = 10
// The gutter label is one line: the ViewModel and its instance.
const MIN_ROW_H = 36
// The row of uncaught errors, above the tracks: a dot per error.
const ERRORS_ROW_H = 26
const MIN_WINDOW = 20_000 // 20 ms
/** Zooming out past the whole session, to step back: up to this many sessions wide. */
const MAX_ZOOM_OUT = 8
const PLAYBACK_SPEEDS = [1, 2, 5, 10]
const ZOOM_PRESETS: { label: string; us: number | 'all' }[] = [
  { label: '2 s', us: 2_000_000 },
  { label: '5 s', us: 5_000_000 },
  { label: '12 s', us: 12_000_000 },
  { label: '30 s', us: 30_000_000 },
  { label: '1 min', us: 60_000_000 },
  { label: '5 min', us: 300_000_000 },
  { label: 'all', us: 'all' },
]

type Rect = [x0: number, y0: number, x1: number, y1: number]

/**
 * Something under the cursor: a flow span (or its policy badge), or a mark —
 * a state change, a sent event, a watch emission — identified by its event.
 */
type Hit = { kind: 'flow'; flow: Flow; rect: Rect; help?: HelpInfo } | { kind: 'mark'; seq: number; t: number; rect: Rect }

interface Badge {
  t: number
  text: string
  flow: Flow
  help?: HelpInfo
}

interface Row {
  track: Track
  top: number
  height: number
  /** Flow id → y of its lane, relative to the row top. */
  laneY: Map<number, number>
  badges: Badge[]
  badgeY: number | null
  markY: number | null
}

function colorOf(flow: Flow): string {
  return flow.kind === 'command' ? '#e2a640' : flow.kind === 'read' ? '#4f8ff0' : '#9d6ef2'
}

/** When a run/read stops occupying its lane; open flows hold it. */
function runEnd(flow: Flow): number {
  if (flow.resultAt !== undefined) return flow.resultAt
  if (flow.endedAt !== undefined) return flow.endedAt
  return flow.status === 'inflight' || flow.status === 'requested' ? Infinity : flow.requestedAt
}

/** Greedy interval packing: a flow takes the first lane that is free when it starts. */
function packLanes(flows: Flow[], spanOf: (flow: Flow) => [number, number]): { count: number; laneOf: Map<number, number> } {
  const laneEnds: number[] = []
  const laneOf = new Map<number, number>()
  const sorted = [...flows].sort((a, b) => a.requestedAt - b.requestedAt || a.id - b.id)
  for (const flow of sorted) {
    const [start, end] = spanOf(flow)
    let lane = laneEnds.findIndex((laneEnd) => laneEnd <= start)
    if (lane === -1) {
      lane = laneEnds.length
      laneEnds.push(end)
    } else {
      laneEnds[lane] = end
    }
    laneOf.set(flow.id, lane)
  }
  return { count: laneEnds.length, laneOf }
}

/** Policy outcomes worth a word under the lanes; consecutive debounces of one key collapse. */
function badgesOf(runs: Flow[]): Badge[] {
  const badges: Badge[] = []
  let debounceRun: { t: number; count: number; flow: Flow } | null = null
  for (const flow of [...runs].sort((a, b) => a.requestedAt - b.requestedAt)) {
    if (flow.decision === 'dropped') {
      badges.push({ t: flow.requestedAt, text: `dropped #${flow.id} → winner #${flow.winnerDispatchId ?? '?'}`, flow })
    } else if (flow.invalidation === 'superseded') {
      badges.push({ t: flow.resultAt ?? flow.requestedAt, text: 'superseded', flow, help: supersededHelp(flow) })
    } else if (flow.decision === 'queued') {
      badges.push({ t: flow.requestedAt, text: `queued #${flow.id}`, flow })
    }
    if (flow.decision === 'debounced') {
      if (debounceRun && flow.requestedAt - debounceRun.t < 2_000_000 && flow.key === debounceRun.flow.key) {
        debounceRun.count++
      } else {
        if (debounceRun) badges.push({ t: debounceRun.t, text: `debounced ×${debounceRun.count}`, flow: debounceRun.flow })
        debounceRun = { t: flow.requestedAt, count: 1, flow }
      }
    }
  }
  if (debounceRun) badges.push({ t: debounceRun.t, text: `debounced ×${debounceRun.count}`, flow: debounceRun.flow })
  return badges.sort((a, b) => a.t - b.t)
}

/** Vertical layout of every track, computed on the whole session so rows never resize with the viewport. `offset`: the rows above the tracks. */
function layoutRows(tracks: Track[], offset: number): Row[] {
  const rows: Row[] = []
  let top = RULER_H + offset
  for (const track of tracks) {
    const watches = track.flows.filter((f) => f.kind === 'watch')
    const runs = track.flows.filter((f) => f.kind !== 'watch')
    const watchLanes = packLanes(watches, (f) => [f.requestedAt, f.endedAt ?? Infinity])
    const runLanes = packLanes(runs, (f) => [f.requestedAt, runEnd(f)])
    const badges = badgesOf(runs)
    const hasMarks = track.states.length > 0 || track.sentEvents.length > 0
    const laneY = new Map<number, number>()
    let y = 0
    for (const [id, lane] of watchLanes.laneOf) laneY.set(id, y + lane * (LANE_H + LANE_GAP))
    y += watchLanes.count * (LANE_H + LANE_GAP)
    for (const [id, lane] of runLanes.laneOf) laneY.set(id, y + lane * (LANE_H + LANE_GAP))
    y += runLanes.count * (LANE_H + LANE_GAP)
    let badgeY: number | null = null
    if (badges.length) {
      badgeY = y
      y += BADGE_H + LANE_GAP
    }
    let markY: number | null = null
    if (hasMarks) {
      markY = y
      y += MARK_H + LANE_GAP
    }
    const contentH = Math.max(0, y - LANE_GAP)
    const height = Math.max(MIN_ROW_H, contentH + 2 * PAD_Y)
    const offset = Math.round((height - contentH) / 2)
    for (const [id, ly] of laneY) laneY.set(id, ly + offset)
    rows.push({
      track,
      top,
      height,
      laneY,
      badges,
      badgeY: badgeY === null ? null : badgeY + offset,
      markY: markY === null ? null : markY + offset,
    })
    top += height
  }
  return rows
}

/** `model.events` is in seq order. */
function eventBySeq(model: SessionModel, seq: number): TraceEvent | undefined {
  const events = model.events
  let lo = 0
  let hi = events.length - 1
  while (lo <= hi) {
    const mid = (lo + hi) >> 1
    const s = events[mid]!.seq
    if (s === seq) return events[mid]
    if (s < seq) lo = mid + 1
    else hi = mid - 1
  }
  return undefined
}

function inRect([x0, y0, x1, y1]: Rect, x: number, y: number, slack: number): boolean {
  return x >= x0 - slack && x <= x1 + slack && y >= y0 && y <= y1
}

export function TimelineBand() {
  const model = useStore((s) => s.model)!
  const version = useStore((s) => s.modelVersion)
  const layout = useStore((s) => s.bands.timeline)
  const toggleBand = useStore((s) => s.toggleBand)
  const maximizeBand = useStore((s) => s.maximizeBand)
  const playhead = useStore((s) => s.playhead)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const selection = useStore((s) => s.selection)
  const select = useStore((s) => s.select)
  const hoveredFlow = useStore((s) => s.hoveredFlow)
  const setHoveredFlow = useStore((s) => s.setHoveredFlow)
  const following = useStore((s) => s.recorder !== 'stopped')
  const appConnected = useStore((s) => s.appConnected)
  const source = useStore((s) => s.source)
  const focusRequest = useStore((s) => s.focusRequest)
  const focusEvent = useStore((s) => s.focusEvent)
  const playing = useStore((s) => s.playing)

  const tracks = useMemo(() => {
    void version
    return tracksOf(model)
  }, [model, version])
  // Uncaught errors belong to no ViewModel: they get a row of their own, on
  // top, as soon as the session has one.
  const uncaught = useMemo(() => {
    void version
    return model.errors.filter((e) => e.kind === 'uncaughtError')
  }, [model, version])
  const errorsRowH = uncaught.length > 0 ? ERRORS_ROW_H : 0
  const rows = useMemo(() => layoutRows(tracks, errorsRowH), [tracks, errorsRowH])
  const totalH = rows.length ? rows[rows.length - 1]!.top + rows[rows.length - 1]!.height : RULER_H + errorsRowH + MIN_ROW_H
  // The lifecycle events of each ViewModel: drawn as the brackets of its track.
  const lifeOf = useMemo(() => {
    void version
    const out = new Map<string, { created?: { seq: number; t: number }; disposed?: { seq: number; t: number } }>()
    for (const e of model.events) {
      if (e.kind !== 'viewModelCreated' && e.kind !== 'viewModelDisposed') continue
      const key = vmKey(e.vm)
      const life = out.get(key) ?? {}
      if (e.kind === 'viewModelCreated') life.created = { seq: e.seq, t: e.t }
      else life.disposed = { seq: e.seq, t: e.t }
      out.set(key, life)
    }
    return out
  }, [model, version])

  // Viewport in microseconds. A recording opens on the whole session; a
  // session being followed live switches to a 30 s window at the live edge
  // (the whole-session view flattens a long run to pixels) — unless the
  // user already picked a zoom.
  const followLive = source?.kind === 'live' && appConnected && following
  const [window_, setWindowState] = useState<number | 'all'>('all')
  const [t0, setT0] = useState(0)
  const userZoomed = useRef(false)
  const setWindow = useCallback((w: number | 'all') => {
    userZoomed.current = true
    setWindowState(w)
  }, [])
  const openedSession = useRef(model.id)
  useEffect(() => {
    if (openedSession.current === model.id) return
    openedSession.current = model.id
    userZoomed.current = false
    setWindowState('all')
    setT0(0)
  }, [model.id])
  useEffect(() => {
    if (followLive && !userZoomed.current) setWindowState(30_000_000)
  }, [followLive])
  const [size, setSize] = useState({ w: 800, h: 300 })
  const wrapRef = useRef<HTMLDivElement>(null)
  const canvasRef = useRef<HTMLCanvasElement>(null)
  const scrollRef = useRef<HTMLDivElement>(null)
  const [hover, setHover] = useState<Hit | null>(null)
  const [hoveredSeq, setHoveredSeq] = useState<number | null>(null)
  const [cursor, setCursor] = useState<{ x: number; y: number } | null>(null)
  const dragging = useRef<'playhead' | null>(null)

  const endT = Math.max(model.endT, 1_000_000)
  const fitSpan = endT * 1.02
  const maxSpan = fitSpan * MAX_ZOOM_OUT
  const span = window_ === 'all' ? fitSpan : window_
  const plotW = Math.max(10, size.w - GUTTER)
  const t1 = t0 + span

  // Keep the live edge in view.
  useEffect(() => {
    if (window_ === 'all') {
      setT0(0)
      return
    }
    if (followLive && playhead === null) {
      setT0(Math.max(0, model.endT - span * 0.85))
    }
  }, [model.endT, followLive, playhead, span, window_])

  // Playback: the playhead advances at `playbackSpeed` × real time, from
  // the start when it was parked at the end, until the end — where a live
  // session hands back to the live edge.
  const followLiveRef = useRef(followLive)
  followLiveRef.current = followLive
  useEffect(() => {
    if (!playing) return
    const s0 = useStore.getState()
    const end0 = Math.max(s0.model?.endT ?? 0, 1)
    if (s0.playhead === null || s0.playhead >= end0 - 1000) s0.setPlayhead(0)
    let last = performance.now()
    const id = setInterval(() => {
      const s = useStore.getState()
      if (!s.model) return
      const now = performance.now()
      const dt = (now - last) * 1000 * s.playbackSpeed
      last = now
      const end = Math.max(s.model.endT, 1)
      const next = (s.playhead ?? 0) + dt
      if (next >= end) {
        s.setPlayhead(followLiveRef.current ? null : end)
        s.setPlaying(false)
      } else {
        s.setPlayhead(next)
      }
    }, 40)
    return () => clearInterval(id)
  }, [playing])

  const xOf = useCallback((t: number) => GUTTER + ((t - t0) / span) * plotW, [t0, span, plotW])
  const tOf = useCallback((x: number) => t0 + ((x - GUTTER) / plotW) * span, [t0, span, plotW])

  useLayoutEffect(() => {
    const el = wrapRef.current
    if (!el) return
    const ro = new ResizeObserver(() => setSize({ w: el.clientWidth, h: el.clientHeight }))
    ro.observe(el)
    setSize({ w: el.clientWidth, h: el.clientHeight })
    return () => ro.disconnect()
  }, [])

  // Live: a new ViewModel appears as the bottom track — keep it in view
  // while the user has not scrolled up (same rule as the event log).
  const stickToBottom = useRef(true)
  const trackCount = tracks.length
  useEffect(() => {
    const el = scrollRef.current
    if (!el) return
    const onScroll = () => {
      stickToBottom.current = el.scrollTop + el.clientHeight >= el.scrollHeight - MIN_ROW_H / 2
    }
    el.addEventListener('scroll', onScroll)
    return () => el.removeEventListener('scroll', onScroll)
  }, [])
  useEffect(() => {
    const el = scrollRef.current
    if (el && followLive && stickToBottom.current) el.scrollTop = el.scrollHeight
  }, [trackCount, followLive])

  // Scrolls the track of a ViewModel into view.
  const revealTrack = useCallback(
    (vm: { type: string; id: number } | undefined) => {
      const row = vm ? rows.find((r) => r.track.vm.type === vm.type && r.track.vm.id === vm.id) : undefined
      const el = scrollRef.current
      if (!row || !el) return
      const top = row.top - RULER_H
      if (top < el.scrollTop || top + row.height > el.scrollTop + el.clientHeight) {
        el.scrollTop = Math.max(0, top - el.clientHeight / 2 + row.height / 2)
      }
    },
    [rows],
  )
  const vmOfEvent = useCallback(
    (seq: number) => {
      const ev = eventBySeq(model, seq)
      const flow = ev && 'dispatchId' in ev && ev.dispatchId !== undefined ? model.flows.get(ev.dispatchId) : undefined
      return flow?.vm ?? (ev && 'vm' in ev ? ev.vm : undefined)
    },
    [model],
  )
  // Scrolls the row of an event into view: its ViewModel's track, or the
  // errors row on top for an uncaught error.
  const revealEvent = useCallback(
    (seq: number) => {
      if (eventBySeq(model, seq)?.kind === 'uncaughtError') {
        if (scrollRef.current) scrollRef.current.scrollTop = 0
      } else {
        revealTrack(vmOfEvent(seq))
      }
    },
    [model, revealTrack, vmOfEvent],
  )

  // The playhead is the time control: when it moves out of the window
  // (an event picked in the log, a chain step), the window follows.
  const view = useRef({ t0, t1, span, window_ })
  view.current = { t0, t1, span, window_ }
  useEffect(() => {
    const v = view.current
    if (playhead === null || v.window_ === 'all') return
    if (playhead < v.t0 || playhead > v.t1) setT0(Math.max(0, playhead - v.span / 2))
  }, [playhead])

  // A selection made elsewhere shows its track.
  useEffect(() => {
    if (!selection) return
    if (selection.type === 'event') revealEvent(selection.seq)
    else if (selection.type === 'flow') revealTrack(model.flows.get(selection.id)?.vm)
    else if (selection.type === 'vm') revealTrack(model.tracks.get(selection.key)?.vm)
  }, [selection, model, revealTrack, revealEvent])

  // Bring a focused event into view: zoom to a few seconds around it when
  // the whole session is shown, pan to it otherwise; scroll to its track.
  const focusedNonce = useRef(0)
  useEffect(() => {
    if (!focusRequest || focusRequest.nonce === focusedNonce.current) return
    focusedNonce.current = focusRequest.nonce
    const t = focusRequest.t
    const next = window_ === 'all' ? 5_000_000 : span
    userZoomed.current = true
    setWindowState(next)
    setT0(Math.max(0, t - next / 2))
    revealEvent(focusRequest.seq)
  }, [focusRequest, window_, span, revealEvent])

  const selectedSeq = selection?.type === 'event' ? selection.seq : null
  const selectedFlowId =
    selection?.type === 'flow'
      ? selection.id
      : selection?.type === 'event'
        ? (() => {
            const ev = eventBySeq(model, selection.seq)
            return ev && 'dispatchId' in ev ? (ev.dispatchId ?? null) : null
          })()
        : null

  // Hit boxes computed during draw: small targets (ticks, markers) win over spans.
  const pointHits = useRef<Hit[]>([])
  const areaHits = useRef<Hit[]>([])

  // ── Draw ──────────────────────────────────────────────────────────────
  useEffect(() => {
    const canvas = canvasRef.current
    if (!canvas) return
    const dpr = window.devicePixelRatio || 1
    const W = size.w
    const H = Math.max(totalH, size.h)
    canvas.width = Math.floor(W * dpr)
    canvas.height = Math.floor(H * dpr)
    canvas.style.width = `${W}px`
    canvas.style.height = `${H}px`
    const ctx = canvas.getContext('2d')!
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.clearRect(0, 0, W, H)
    const css = getComputedStyle(canvas)
    const fontMono = css.getPropertyValue('--font-mono') || 'monospace'
    const mono = `${css.getPropertyValue('--fs-mono') || '12px'} ${fontMono}`
    const barFont = `11px ${fontMono}`
    const badgeFont = `10.5px ${fontMono}`
    const ui = `11px ${css.getPropertyValue('--font-ui') || 'sans-serif'}`
    pointHits.current = []
    areaHits.current = []

    // Grid + ruler.
    const niceStep = (() => {
      const target = span / Math.max(4, plotW / 110)
      const steps = [
        1000, 2000, 5000, 10_000, 20_000, 50_000, 100_000, 200_000, 500_000, 1_000_000, 2_000_000, 5_000_000,
        10_000_000, 30_000_000, 60_000_000, 120_000_000, 300_000_000, 600_000_000,
      ]
      return steps.find((s) => s >= target) ?? steps[steps.length - 1]!
    })()
    ctx.fillStyle = css.getPropertyValue('--bg-band').trim()
    ctx.fillRect(GUTTER, 0, plotW, RULER_H)
    ctx.font = mono
    ctx.textBaseline = 'middle'
    for (let t = Math.ceil(t0 / niceStep) * niceStep; t <= t1; t += niceStep) {
      const x = xOf(t)
      ctx.strokeStyle = '#1a1d2a'
      ctx.beginPath()
      ctx.moveTo(Math.round(x) + 0.5, RULER_H)
      ctx.lineTo(Math.round(x) + 0.5, H)
      ctx.stroke()
      ctx.fillStyle = css.getPropertyValue('--fg-3').trim()
      ctx.fillText(formatTick(t), x + 5, RULER_H / 2)
    }
    ctx.strokeStyle = '#1d2130'
    ctx.beginPath()
    ctx.moveTo(0, RULER_H + 0.5)
    ctx.lineTo(W, RULER_H + 0.5)
    ctx.stroke()

    // Uncaught errors: a row above the tracks, a red dot per error — ringed
    // when the framework reported it (a build, layout, or gesture callback
    // threw) — and, beside it, how many identical ones it stands for.
    if (errorsRowH > 0) {
      const top = RULER_H
      ctx.strokeStyle = '#1d2130'
      ctx.beginPath()
      ctx.moveTo(0, top + errorsRowH + 0.5)
      ctx.lineTo(W, top + errorsRowH + 0.5)
      ctx.stroke()
      const cy = top + errorsRowH / 2
      ctx.font = badgeFont
      for (const e of uncaught) {
        if (e.kind !== 'uncaughtError' || e.t < t0 || e.t > t1) continue
        const x = xOf(e.t)
        const lit = e.seq === selectedSeq || e.seq === hoveredSeq
        drawDot(ctx, x, cy, lit ? 4.5 : 3.5, lit ? '#ff8a96' : '#ee5566', lit ? '#ffffff' : e.source === 'framework' ? '#ffb4bb' : null)
        if (e.coalesced > 0) {
          ctx.fillStyle = '#ffb4bb'
          ctx.fillText(`×${e.coalesced + 1}`, x + 7, cy)
        }
        pointHits.current.push({ kind: 'mark', seq: e.seq, t: e.t, rect: [x - 5, cy - 6, x + 5, cy + 6] })
      }
      ctx.font = mono
    }

    // Tracks.
    for (const row of rows) {
      const { track, top, height } = row
      ctx.strokeStyle = '#1d2130'
      ctx.beginPath()
      ctx.moveTo(0, top + height + 0.5)
      ctx.lineTo(W, top + height + 0.5)
      ctx.stroke()
      // Life span shading (before creation / after disposal).
      if (track.createdAt !== undefined && track.createdAt > t0) {
        ctx.fillStyle = 'rgba(255,255,255,0.035)'
        ctx.fillRect(GUTTER, top, Math.min(xOf(track.createdAt), W) - GUTTER, height)
      }
      if (track.disposedAt !== undefined && track.disposedAt < t1) {
        ctx.fillStyle = 'rgba(255,255,255,0.035)'
        ctx.fillRect(Math.max(GUTTER, xOf(track.disposedAt)), top, W, height)
      }
      if (track.flows.length === 0 && track.states.length <= 1 && track.sentEvents.length === 0) {
        ctx.fillStyle = '#3a4056'
        ctx.font = ui
        ctx.fillText('no events recorded', GUTTER + 12, top + height / 2)
        ctx.font = mono
      }

      // Watches: one lane per concurrent subscription.
      for (const flow of track.flows) {
        if (flow.kind !== 'watch') continue
        const start = flow.requestedAt
        const end = flow.endedAt ?? (followLive ? model.endT : Math.max(model.endT, flow.requestedAt))
        if (end < t0 || start > t1) continue
        const y = top + row.laneY.get(flow.id)!
        const x0 = Math.max(GUTTER, xOf(start))
        const x1 = Math.min(W, xOf(end))
        const w = Math.max(2, x1 - x0)
        const selected = flow.id === selectedFlowId
        const hov = flow.id === hoveredFlow
        ctx.fillStyle = selected ? 'rgba(157,110,242,0.32)' : hov ? 'rgba(157,110,242,0.24)' : 'rgba(157,110,242,0.14)'
        ctx.fillRect(x0, y, w, LANE_H)
        ctx.strokeStyle = flow.error ? '#ee5566' : selected ? '#c6a8ff' : 'rgba(157,110,242,0.7)'
        ctx.lineWidth = selected ? 1.5 : 1
        ctx.strokeRect(x0 + 0.5, y + 0.5, w - 1, LANE_H - 1)
        ctx.lineWidth = 1
        if (w > 48) {
          ctx.save()
          ctx.beginPath()
          ctx.rect(x0, y, w, LANE_H)
          ctx.clip()
          ctx.fillStyle = '#d9cbff'
          ctx.font = barFont
          ctx.fillText(`${flow.messageType} #${flow.id}`, x0 + 6, y + LANE_H / 2)
          ctx.restore()
        }
        areaHits.current.push({ kind: 'flow', flow, rect: [x0, y, x0 + w, y + LANE_H] })
        // Emissions: a dot on the bar's midline per emission — each one an
        // event of its own, drawn like the state and event marks.
        const cy = y + LANE_H / 2
        for (const em of flow.emissions) {
          if (em.t < t0 || em.t > t1) continue
          const x = xOf(em.t)
          const isError = em.state.$type.startsWith('AsyncError')
          const lit = em.seq === selectedSeq || em.seq === hoveredSeq
          drawDot(ctx, x, cy, lit ? 4.5 : 3.5, isError ? '#ee5566' : lit ? '#e6dcff' : '#a86dff', lit ? '#ffffff' : null)
          pointHits.current.push({ kind: 'mark', seq: em.seq, t: em.t, rect: [x - 5, cy - 6, x + 5, cy + 6] })
        }
      }

      // Runs / reads: one lane per concurrent dispatch.
      for (const flow of track.flows) {
        if (flow.kind === 'watch') continue
        const start = flow.sentAt ?? flow.requestedAt
        const end =
          flow.resultAt ?? flow.endedAt ?? (flow.status === 'inflight' || flow.status === 'requested' ? model.endT : start)
        const visibleEnd = Math.max(end, start + 1)
        if (visibleEnd < t0 || flow.requestedAt > t1) continue
        const y = top + row.laneY.get(flow.id)!
        const h = LANE_H
        const color = colorOf(flow)
        const selected = flow.id === selectedFlowId
        const hov = flow.id === hoveredFlow
        // Waiting segment (debounced / queued): thin line from request to dispatch.
        if (flow.sentAt !== undefined && flow.sentAt > flow.requestedAt + 500) {
          ctx.strokeStyle = 'rgba(232,200,74,0.6)'
          ctx.setLineDash([2, 3])
          ctx.beginPath()
          ctx.moveTo(xOf(flow.requestedAt), y + h / 2 + 0.5)
          ctx.lineTo(xOf(flow.sentAt), y + h / 2 + 0.5)
          ctx.stroke()
          ctx.setLineDash([])
        }
        if (flow.status === 'dropped') {
          // A dropped request: a small hollow marker at its request time.
          const x = xOf(flow.requestedAt)
          ctx.strokeStyle = selected ? '#ffffff' : hov ? '#f7e58a' : '#e8c84a'
          ctx.strokeRect(Math.round(x) - 2.5, y + h / 2 - 4.5, 5, 9)
          pointHits.current.push({ kind: 'flow', flow, rect: [x - 4, y, x + 4, y + h] })
          continue
        }
        const x0 = Math.max(GUTTER, xOf(start))
        const x1 = Math.min(W, xOf(visibleEnd))
        const w = Math.max(3, x1 - x0)
        ctx.fillStyle = hexAlpha(color, selected ? 0.55 : hov ? 0.42 : 0.3)
        ctx.fillRect(x0, y, w, h)
        ctx.strokeStyle = flow.error ? '#ee5566' : selected ? '#ffffff' : color
        ctx.lineWidth = selected ? 1.5 : 1
        ctx.strokeRect(x0 + 0.5, y + 0.5, w - 1, h - 1)
        ctx.lineWidth = 1
        if (flow.status === 'inflight' && followLive) {
          ctx.fillStyle = hexAlpha(color, 0.9)
          ctx.fillRect(x1 - 3, y, 3, h)
        }
        if (w > 28) {
          ctx.save()
          ctx.beginPath()
          ctx.rect(x0, y, w, h)
          ctx.clip()
          ctx.fillStyle = flow.error ? '#ffb4bb' : '#f1f3f8'
          ctx.font = barFont
          ctx.fillText(flow.messageType, x0 + 6, y + h / 2)
          ctx.restore()
        }
        areaHits.current.push({ kind: 'flow', flow, rect: [x0, y, x0 + w, y + h] })
      }

      // Policy badges — each one selects the flow it talks about.
      if (row.badgeY !== null) {
        const by = top + row.badgeY
        ctx.font = badgeFont
        let lastBadgeEnd = -Infinity
        for (const b of row.badges) {
          if (b.t < t0 || b.t > t1) continue
          let x = xOf(b.t)
          const tw = ctx.measureText(b.text).width + 12
          if (x < lastBadgeEnd + 4) x = lastBadgeEnd + 4
          const lit = b.flow.id === selectedFlowId || b.flow.id === hoveredFlow
          ctx.fillStyle = lit ? 'rgba(232,200,74,0.22)' : 'rgba(232,200,74,0.12)'
          ctx.strokeStyle = lit ? '#f0d96a' : 'rgba(232,200,74,0.7)'
          roundRect(ctx, x, by, tw, BADGE_H, 3)
          ctx.fill()
          ctx.stroke()
          ctx.fillStyle = '#f0d96a'
          ctx.fillText(b.text, x + 6, by + BADGE_H / 2)
          areaHits.current.push({ kind: 'flow', flow: b.flow, rect: [x, by, x + tw, by + BADGE_H], help: b.help })
          lastBadgeEnd = x + tw
        }
        ctx.font = mono
      }

      // Marks: a dot per state change (cyan) and per sent event (indigo, ringed).
      if (row.markY !== null) {
        const cy = top + row.markY + MARK_H / 2
        const dot = (x: number, r: number, fill: string, ring: string | null) => drawDot(ctx, x, cy, r, fill, ring)
        for (const s of track.states) {
          if (s.t < t0 || s.t > t1) continue
          const x = xOf(s.t)
          const lit = s.seq === selectedSeq || s.seq === hoveredSeq
          dot(x, lit ? 4.5 : 3.5, lit ? '#b6f4fb' : '#4fd3e2', lit ? '#ffffff' : null)
          pointHits.current.push({ kind: 'mark', seq: s.seq, t: s.t, rect: [x - 5, cy - 6, x + 5, cy + 6] })
        }
        for (const e of track.sentEvents) {
          if (e.t < t0 || e.t > t1) continue
          const x = xOf(e.t)
          const lit = e.seq === selectedSeq || e.seq === hoveredSeq
          dot(x, lit ? 4.5 : 3.5, lit ? '#c4c7ff' : '#7c82f2', lit ? '#ffffff' : '#c4c7ff')
          pointHits.current.push({ kind: 'mark', seq: e.seq, t: e.t, rect: [x - 5, cy - 6, x + 5, cy + 6] })
        }
      }

      // Lifecycle: the track opens with a bracket at creation and closes
      // with one at disposal — each the event it stands for.
      const life = lifeOf.get(track.key)
      const bracket = (mark: { seq: number; t: number }, side: 1 | -1) => {
        if (mark.t < t0 || mark.t > t1) return
        const x = Math.round(xOf(mark.t)) + 0.5
        const lit = mark.seq === selectedSeq || mark.seq === hoveredSeq
        ctx.strokeStyle = lit ? '#ffffff' : 'rgba(79,211,226,0.6)'
        ctx.lineWidth = lit ? 2 : 1
        ctx.beginPath()
        ctx.moveTo(x + 4 * side, top + 4.5)
        ctx.lineTo(x, top + 4.5)
        ctx.lineTo(x, top + height - 3.5)
        ctx.lineTo(x + 4 * side, top + height - 3.5)
        ctx.stroke()
        ctx.lineWidth = 1
        pointHits.current.push({ kind: 'mark', seq: mark.seq, t: mark.t, rect: [x - 4, top, x + 4, top + height] })
      }
      if (life?.created) bracket(life.created, 1)
      if (life?.disposed) bracket(life.disposed, -1)
    }

    // Playhead.
    const ph = playhead ?? (followLive ? model.endT : null)
    if (ph !== null && ph >= t0 && ph <= t1) {
      const x = Math.round(xOf(ph)) + 0.5
      ctx.strokeStyle = playhead === null ? 'rgba(255,255,255,0.35)' : '#f1f3f8'
      ctx.beginPath()
      ctx.moveTo(x, 0)
      ctx.lineTo(x, H)
      ctx.stroke()
      ctx.fillStyle = playhead === null ? 'rgba(255,255,255,0.3)' : '#e4e7ef'
      ctx.beginPath()
      ctx.moveTo(x - 5, RULER_H - 9)
      ctx.lineTo(x + 5, RULER_H - 9)
      ctx.lineTo(x, RULER_H - 1)
      ctx.closePath()
      ctx.fill()
    }

    // Gutter background over the plot (labels are DOM).
    ctx.fillStyle = '#0f1118'
    ctx.fillRect(0, 0, GUTTER, H)
    ctx.strokeStyle = '#1d2130'
    ctx.beginPath()
    ctx.moveTo(GUTTER + 0.5, 0)
    ctx.lineTo(GUTTER + 0.5, H)
    ctx.stroke()
  }, [rows, lifeOf, uncaught, errorsRowH, totalH, size, t0, span, plotW, xOf, playhead, selectedFlowId, selectedSeq, hoveredFlow, hoveredSeq, followLive, model, version, t1])

  const hitTest = (x: number, y: number): Hit | null => {
    for (const h of pointHits.current) if (inRect(h.rect, x, y, 2)) return h
    // Later-drawn spans sit on top.
    for (let i = areaHits.current.length - 1; i >= 0; i--) {
      const h = areaHits.current[i]!
      if (inRect(h.rect, x, y, 1)) return h
    }
    return null
  }

  const localPoint = (e: { clientX: number; clientY: number }) => {
    const rect = canvasRef.current!.getBoundingClientRect()
    return { x: e.clientX - rect.left, y: e.clientY - rect.top }
  }

  const clearHover = () => {
    setHover(null)
    setHoveredFlow(null)
    setHoveredSeq(null)
  }

  const onMouseMove = (e: React.MouseEvent) => {
    const p = localPoint(e)
    if (dragging.current === 'playhead') {
      setPlayhead(Math.max(0, Math.min(endT, tOf(p.x))))
      return
    }
    if (p.x < GUTTER) {
      clearHover()
      return
    }
    const hit = hitTest(p.x, p.y)
    setHover(hit)
    setCursor({ x: e.clientX, y: e.clientY })
    setHoveredFlow(hit?.kind === 'flow' ? hit.flow.id : null)
    setHoveredSeq(hit?.kind === 'mark' ? hit.seq : null)
  }

  const onMouseDown = (e: React.MouseEvent) => {
    const p = localPoint(e)
    if (p.x < GUTTER) return
    const hit = hitTest(p.x, p.y)
    if (hit?.kind === 'flow') {
      select({ type: 'flow', id: hit.flow.id })
      setPlayhead(hit.flow.requestedAt)
      return
    }
    if (hit?.kind === 'mark') {
      select({ type: 'event', seq: hit.seq })
      setPlayhead(hit.t)
      return
    }
    // An empty spot scrubs the playhead; a plain click there (no drag) also
    // clears the selection, wherever it was made.
    dragging.current = 'playhead'
    setPlayhead(Math.max(0, Math.min(endT, tOf(p.x))))
    const down = { x: e.clientX, y: e.clientY }
    const onUp = (ev: MouseEvent) => {
      dragging.current = null
      window.removeEventListener('mouseup', onUp)
      if (Math.abs(ev.clientX - down.x) < 3 && Math.abs(ev.clientY - down.y) < 3) select(null)
    }
    window.addEventListener('mouseup', onUp)
  }

  // Wheel: ⌘/ctrl zooms around the cursor, horizontal (or shift) pans.
  // React registers `onWheel` as a passive listener, where preventDefault is
  // a no-op — the band would scroll (and the page zoom) along with the
  // gesture — so the listener is attached natively, non-passive.
  const onWheel = useRef<(e: WheelEvent) => void>(() => {})
  onWheel.current = (e: WheelEvent) => {
    if (e.ctrlKey || e.metaKey) {
      e.preventDefault()
      const p = localPoint(e)
      const anchorT = tOf(Math.max(GUTTER, p.x))
      const factor = e.deltaY > 0 ? 1.2 : 1 / 1.2
      const next = Math.max(MIN_WINDOW, Math.min(maxSpan, span * factor))
      const ratio = (anchorT - t0) / span
      setWindow(next)
      setT0(Math.max(0, anchorT - ratio * next))
    } else if (Math.abs(e.deltaX) > Math.abs(e.deltaY) || e.shiftKey) {
      if (window_ === 'all') return
      e.preventDefault()
      const delta = (e.deltaX || e.deltaY) * (span / plotW)
      setT0(Math.max(0, Math.min(Math.max(0, endT - span * 0.2), t0 + delta)))
    }
  }
  useEffect(() => {
    const el = canvasRef.current
    if (!el) return
    const handler = (e: WheelEvent) => onWheel.current(e)
    el.addEventListener('wheel', handler, { passive: false })
    return () => el.removeEventListener('wheel', handler)
  }, [])

  const zoomBy = (factor: number) => {
    const center = playhead ?? t0 + span / 2
    const next = Math.max(MIN_WINDOW, Math.min(maxSpan, span * factor))
    setWindow(next)
    setT0(Math.max(0, center - next / 2))
  }

  // Double-click: bring the thing into view everywhere (log, map).
  const onDoubleClick = (e: React.MouseEvent) => {
    const p = localPoint(e)
    if (p.x < GUTTER) return
    const hit = hitTest(p.x, p.y)
    if (!hit) return
    focusEvent(hit.kind === 'mark' ? hit.seq : (hit.flow.events[0]?.seq ?? -1))
  }

  const collapsed = layout.collapsed

  return (
    <Band
      icon={<Activity />}
      title="Timeline"
      strip={
        <OverviewStrip
          model={model}
          version={version}
          endT={endT}
          fitSpan={fitSpan}
          playhead={playhead}
          win={collapsed ? null : { t0, span }}
          onScrub={(t) => setPlayhead(t)}
          onWindow={(nt0, nspan) => {
            setWindow(nspan)
            setT0(nt0)
          }}
        />
      }
      actions={
        <>
          {!collapsed && (
          <label className="pill">
            Zoom
            <select
              value={String(window_)}
              onChange={(e) => {
                const v = e.target.value === 'all' ? 'all' : Number(e.target.value)
                setWindow(v)
                if (v !== 'all') setT0(Math.max(0, (playhead ?? model.endT) - v * 0.7))
              }}
            >
              {ZOOM_PRESETS.map((z) => (
                <option key={z.label} value={String(z.us)}>
                  {z.label}
                </option>
              ))}
              {window_ !== 'all' && !ZOOM_PRESETS.some((z) => z.us === window_) && (
                // A wheel zoom lands between presets: show the actual window.
                <option value={String(window_)}>{formatDuration(window_)}</option>
              )}
            </select>
          </label>
          )}
          {!collapsed && (
            <>
              <button className="btn ghost small" onClick={() => zoomBy(1 / 1.6)} title="Zoom in (⌘ + wheel)">
                <ZoomIn />
              </button>
              <button className="btn ghost small" onClick={() => zoomBy(1.6)} title="Zoom out (past the whole session to step back)">
                <ZoomOut />
              </button>
            </>
          )}
        </>
      }
      layout={layout}
      onToggle={() => toggleBand('timeline')}
      onMaximize={() => maximizeBand(layout.maximized ? null : 'timeline')}
    >
      <div className="timeline" ref={wrapRef}>
        <div className="timeline__scroll" ref={scrollRef}>
          <OverlayScrollbar scroller={scrollRef} />
          <div className="timeline__labels" style={{ top: RULER_H }}>
            {errorsRowH > 0 && <ErrorsLabel count={uncaught.length} height={errorsRowH} />}
            {rows.map((row) => (
              <TrackLabel key={row.track.key} track={row.track} height={row.height} />
            ))}
            {rows.length === 0 && <div className="muted timeline__none">No ViewModel observed yet.</div>}
          </div>
          <canvas
            ref={canvasRef}
            className="timeline__canvas"
            style={{ cursor: hover ? 'pointer' : 'crosshair' }}
            onMouseMove={onMouseMove}
            onMouseLeave={clearHover}
            onMouseDown={onMouseDown}
            onDoubleClick={onDoubleClick}
          />
        </div>
        {hover && cursor && <HitTooltip hit={hover} model={model} at={cursor} />}
      </div>
    </Band>
  )
}

/**
 * The whole session on one line: event density per pixel column (colored
 * by nature, errors as red ticks), the playhead, and — when the detail is
 * open — the window it shows, to drag or resize.
 */
function OverviewStrip({
  model,
  version,
  endT,
  fitSpan,
  playhead,
  win,
  onScrub,
  onWindow,
}: {
  model: SessionModel
  version: number
  endT: number
  fitSpan: number
  playhead: number | null
  win: { t0: number; span: number } | null
  onScrub: (t: number) => void
  onWindow: (t0: number, span: number) => void
}) {
  const playing = useStore((s) => s.playing)
  const playbackSpeed = useStore((s) => s.playbackSpeed)
  const setPlaying = useStore((s) => s.setPlaying)
  const setPlaybackSpeed = useStore((s) => s.setPlaybackSpeed)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const select = useStore((s) => s.select)
  const selection = useStore((s) => s.selection)
  const logEvents = useStore((s) => s.logEvents)
  const source = useStore((s) => s.source)
  const wrapRef = useRef<HTMLDivElement>(null)
  const canvasRef = useRef<HTMLCanvasElement>(null)
  // The canvas fills its frame; the CSS decides the size.
  const [{ w, h }, setSize] = useState({ w: 800, h: 40 })
  const [cursor, setCursor] = useState('crosshair')
  useLayoutEffect(() => {
    const el = wrapRef.current
    if (!el) return
    const measure = () => setSize({ w: el.clientWidth, h: el.clientHeight })
    const ro = new ResizeObserver(measure)
    ro.observe(el)
    measure()
    return () => ro.disconnect()
  }, [])
  const plotW = Math.max(10, w)
  const xOf = useCallback((t: number) => (t / fitSpan) * plotW, [fitSpan, plotW])
  const tOf = useCallback((x: number) => (x / plotW) * fitSpan, [fitSpan, plotW])
  const state = useRef({ win, endT, fitSpan, xOf, tOf })
  state.current = { win, endT, fitSpan, xOf, tOf }

  // Density: one bucket per 3 px column.
  const buckets = useMemo(() => {
    void version
    const n = Math.max(1, Math.floor(plotW / 3))
    const out = Array.from({ length: n }, () => ({ command: 0, read: 0, watch: 0, state: 0, other: 0, error: 0 }))
    const at = (t: number) => out[Math.min(n - 1, Math.max(0, Math.floor((t / fitSpan) * n)))]!
    for (const e of model.events) {
      const b = at(e.t)
      switch (e.kind) {
        case 'stateChanged':
        case 'viewModelCreated':
        case 'eventSent':
          b.state++
          break
        case 'watchStarted':
        case 'watchEmission':
        case 'watchEnded':
          b.watch++
          break
        case 'dispatchRequested':
        case 'dispatchSent':
        case 'resultReceived':
        case 'policyOutcome':
          if (flowOfEvent(model, e)?.kind === 'read') b.read++
          else b.command++
          break
        default:
          b.other++
      }
    }
    for (const e of model.errors) at(e.t).error++
    return out
  }, [model, version, plotW, fitSpan])

  useEffect(() => {
    const canvas = canvasRef.current
    if (!canvas) return
    const dpr = window.devicePixelRatio || 1
    const W = w
    const H = h
    canvas.width = Math.floor(W * dpr)
    canvas.height = Math.floor(H * dpr)
    canvas.style.width = `${W}px`
    canvas.style.height = `${H}px`
    const ctx = canvas.getContext('2d')!
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0)
    ctx.clearRect(0, 0, W, H)
    // Density bars, stacked by nature, sqrt-scaled so a busy second does
    // not flatten the rest.
    const max = Math.max(1, ...buckets.map((b) => b.command + b.read + b.watch + b.state + b.other))
    const base = H - 6
    const room = H - 14
    buckets.forEach((b, i) => {
      const total = b.command + b.read + b.watch + b.state + b.other
      if (total === 0) return
      const x = i * 3
      const h = Math.max(2, room * Math.sqrt(total / max))
      let y = base
      const parts: [number, string][] = [
        [b.state, 'rgba(79,211,226,0.75)'],
        [b.watch, 'rgba(157,110,242,0.8)'],
        [b.read, 'rgba(79,143,240,0.85)'],
        [b.command, 'rgba(226,166,64,0.9)'],
        [b.other, 'rgba(107,115,137,0.7)'],
      ]
      for (const [count, color] of parts) {
        if (!count) continue
        const ph = (h * count) / total
        ctx.fillStyle = color
        ctx.fillRect(x, y - ph, 2, ph)
        y -= ph
      }
      if (b.error) {
        ctx.fillStyle = '#ee5566'
        ctx.fillRect(x, y - 4, 2, 3)
      }
    })
    // Live edge / end of session.
    const xEnd = xOf(endT)
    ctx.fillStyle = 'rgba(255,255,255,0.03)'
    ctx.fillRect(xEnd, 0, W - xEnd, H)
    // The detail's window.
    if (win) {
      const xL = Math.max(0, xOf(win.t0))
      const xR = Math.min(W, xOf(win.t0 + win.span))
      ctx.fillStyle = 'rgba(255,255,255,0.07)'
      ctx.fillRect(xL, 0, xR - xL, H)
      ctx.fillStyle = '#5d6685'
      ctx.fillRect(xL, 0, xR - xL, 3)
      ctx.fillRect(Math.round(xL), 0, 1, H)
      ctx.fillRect(Math.round(xR) - 1, 0, 1, H)
    }
    // Playhead.
    const ph = playhead ?? endT
    const x = Math.round(xOf(ph)) + 0.5
    ctx.strokeStyle = playhead === null ? 'rgba(255,255,255,0.4)' : '#f1f3f8'
    ctx.beginPath()
    ctx.moveTo(x, 0)
    ctx.lineTo(x, H)
    ctx.stroke()
    ctx.fillStyle = playhead === null ? 'rgba(255,255,255,0.4)' : '#f1f3f8'
    ctx.beginPath()
    ctx.moveTo(x - 4, 0)
    ctx.lineTo(x + 4, 0)
    ctx.lineTo(x, 6)
    ctx.closePath()
    ctx.fill()
  }, [buckets, w, h, endT, xOf, playhead, win])

  type Zone = 'left' | 'right' | 'grip' | 'scrub'
  const zoneAt = (x: number, y: number): Zone => {
    const { win: cur, xOf: xo } = state.current
    if (!cur) return 'scrub'
    const xL = xo(cur.t0)
    const xR = xo(cur.t0 + cur.span)
    if (Math.abs(x - xL) <= 5) return 'left'
    if (Math.abs(x - xR) <= 5) return 'right'
    if (y <= 8 && x > xL && x < xR) return 'grip'
    return 'scrub'
  }
  const local = (e: { clientX: number; clientY: number }) => {
    const r = canvasRef.current!.getBoundingClientRect()
    return { x: e.clientX - r.left, y: e.clientY - r.top }
  }
  const onMouseMove = (e: React.MouseEvent) => {
    const p = local(e)
    const z = zoneAt(p.x, p.y)
    setCursor(z === 'left' || z === 'right' ? 'col-resize' : z === 'grip' ? 'grab' : 'crosshair')
  }
  const onMouseDown = (e: React.MouseEvent) => {
    const p = local(e)
    e.preventDefault()
    const zone = zoneAt(p.x, p.y)
    const start = { x: p.x, win: state.current.win }
    const apply = (x: number) => {
      const { win: cur, endT: end, tOf: to } = state.current
      const t = Math.max(0, Math.min(end, to(x)))
      if (zone === 'scrub' || !cur || !start.win) {
        onScrub(t)
        return
      }
      const t1 = cur.t0 + cur.span
      if (zone === 'left') {
        const nt0 = Math.min(t, t1 - MIN_WINDOW)
        onWindow(Math.max(0, nt0), t1 - Math.max(0, nt0))
      } else if (zone === 'right') {
        const nt1 = Math.max(t, cur.t0 + MIN_WINDOW)
        onWindow(cur.t0, nt1 - cur.t0)
      } else {
        const delta = to(x) - to(start.x)
        const nt0 = Math.max(0, Math.min(Math.max(0, end - start.win.span * 0.2), start.win.t0 + delta))
        onWindow(nt0, start.win.span)
      }
    }
    apply(p.x)
    const onMove = (ev: MouseEvent) => apply(local(ev).x)
    const onUp = () => {
      window.removeEventListener('mousemove', onMove)
      window.removeEventListener('mouseup', onUp)
    }
    window.addEventListener('mousemove', onMove)
    window.addEventListener('mouseup', onUp)
  }
  const atLiveEdge = playhead === null
  const now = playhead ?? endT
  const go = (t: number | null) => {
    setPlaying(false)
    setPlayhead(t)
  }
  // Previous / next row of the log, the same step as ↑ / ↓ there.
  const step = (dir: 1 | -1) => {
    const next = stepLog(logEvents, selection?.type === 'event' ? selection.seq : null, playhead, dir)
    if (!next) return
    setPlaying(false)
    // A step moves; it does not open the inspector.
    select({ type: 'event', seq: next.seq }, { inspect: false })
    setPlayhead(next.t)
  }
  return (
    <div className="timeline__foot">
      <div className="timeline__stripPlot" ref={wrapRef}>
        <canvas ref={canvasRef} style={{ cursor }} onMouseMove={onMouseMove} onMouseDown={onMouseDown} />
      </div>
      <div className="timeline__transport">
        <span className="mono timeline__clock">
          {formatClock(now)} <span className="dim">/ {formatClock(endT)}</span>
        </span>
        <span className="timeline__buttons">
          <button title="Go to start" onClick={() => go(0)}>
            <SkipBack />
          </button>
          <button title="Previous event (↑)" onClick={() => step(-1)}>
            <StepBack />
          </button>
          <button className="play" title={playing ? 'Pause (space)' : 'Play (space)'} onClick={() => setPlaying(!playing)}>
            {playing ? <Pause /> : <Play />}
          </button>
          <button title="Next event (↓)" onClick={() => step(1)}>
            <StepForward />
          </button>
          <button title="Go to end" onClick={() => go(source?.kind === 'live' ? null : endT)}>
            <SkipForward />
          </button>
        </span>
        <span className="timeline__right">
          <div className="segmented" title="Playback speed">
            {PLAYBACK_SPEEDS.map((speed) => (
              <button key={speed} className={playbackSpeed === speed ? 'on' : ''} aria-pressed={playbackSpeed === speed} onClick={() => setPlaybackSpeed(speed)}>
                {speed}×
              </button>
            ))}
          </div>
          {source?.kind === 'live' && (
            <button
              className={`pill${atLiveEdge ? ' on' : ''}`}
              title={atLiveEdge ? 'Following the live edge' : 'Back to the live edge'}
              onClick={() => go(null)}
            >
              <Radio /> Live
            </button>
          )}
        </span>
      </div>
    </div>
  )
}

/** The ViewModel and its instance: what the track draws says the rest. */
function TrackLabel({ track, height }: { track: Track; height: number }) {
  const select = useStore((s) => s.select)
  const selection = useStore((s) => s.selection)
  const selected = selection?.type === 'vm' && selection.key === track.key
  return (
    <button
      className={`timeline__label${selected ? ' selected' : ''}`}
      style={{ height }}
      onClick={() => select({ type: 'vm', key: track.key })}
      title={`${track.vm.type} #${track.vm.id}`}
    >
      <span className="mono k-vm timeline__label-name">
        {track.vm.type}
        <span className="muted"> #{track.vm.id}</span>
      </span>
    </button>
  )
}

/** The row of uncaught errors — no ViewModel owns them. A click opens the Errors tab of the log. */
function ErrorsLabel({ count, height }: { count: number; height: number }) {
  const setFilters = useStore((s) => s.setFilters)
  return (
    <button
      className="timeline__label"
      style={{ height }}
      onClick={() => setFilters({ eventsTab: 'errors' })}
      title="Errors outside any flow: a widget's build, an unawaited future. Click for the Errors tab."
    >
      <span className="mono k-error timeline__label-name">
        Uncaught errors
        <span className="muted"> {count}</span>
      </span>
    </button>
  )
}

function HitTooltip({ hit, model, at }: { hit: Hit; model: SessionModel; at: { x: number; y: number } }) {
  const lines: { text: string; cls: string }[] = []
  let help: HelpInfo | undefined
  if (hit.kind === 'flow') {
    const flow = hit.flow
    help = hit.help ?? (flow.decision ? outcomeHelp(flow.decision, flow) : flow.policy ? policyHelp(flow.policy, flow) : undefined)
    lines.push({ text: `#${flow.id} ${flow.messageType}`, cls: 'k-' + flow.kind })
    lines.push({ text: `${flow.kind} · ${flow.vm.type} · ${flow.status}`, cls: 'dim' })
    if (flow.policy) {
      lines.push({
        text: `policy ${flow.policy.type}${flow.policy.debounceMs ? ` ${flow.policy.debounceMs} ms` : ''}${flow.decision ? ` → ${flow.decision}` : ''}`,
        cls: 'dim',
      })
    }
    if (flow.handler) lines.push({ text: `handler ${flow.handler}`, cls: 'dim' })
    if (flow.durationUs !== undefined) lines.push({ text: `duration ${formatDuration(flow.durationUs)}`, cls: 'dim' })
    if (flow.kind === 'watch') lines.push({ text: `${flow.emissions.length} emissions${flow.endReason ? ` · ended ${flow.endReason}` : ''}`, cls: 'dim' })
    if (flow.error) lines.push({ text: 'error', cls: 'k-error' })
  } else {
    const event = eventBySeq(model, hit.seq)
    if (!event) return null
    const d = describeEvent(model, event)
    if (event.kind === 'policyOutcome') help = outcomeHelp(event.decision, d.flow, event.winnerDispatchId)
    lines.push({ text: `${event.kind}${d.flowId !== null ? ` #${d.flowId}` : ''} · ${d.subject}`, cls: d.isError ? 'k-error' : d.kindClass })
    lines.push({ text: `${d.owner ? `${d.owner} · ` : ''}${formatClock(event.t)}`, cls: 'dim' })
    if (event.kind === 'stateChanged') {
      const fields = changedFieldsOf(model, event)
      lines.push({ text: fields === null ? 'first state' : fields.length ? `changed ${fieldsLabel(fields)}` : 'no field changed', cls: 'dim' })
    } else {
      const detail = logDetail(model, event, d)
      if (detail) lines.push({ text: detail, cls: d.isError ? 'k-error' : 'dim' })
    }
  }
  return (
    <FloatingTooltip anchor={{ left: at.x + 14, right: at.x + 14, top: at.y, bottom: at.y }} passive>
      <div className={`timeline__tooltipContext mono${help ? ' with-help' : ''}`}>
        {lines.map((l, i) => <div key={i} className={l.cls}>{l.text}</div>)}
      </div>
      {help && <HelpContent info={help} />}
    </FloatingTooltip>
  )
}

/** A filled dot, ringed when `ring` is given — the one mark of the timeline. */
function drawDot(ctx: CanvasRenderingContext2D, x: number, cy: number, r: number, fill: string, ring: string | null) {
  ctx.beginPath()
  ctx.arc(x, cy, r, 0, Math.PI * 2)
  ctx.fillStyle = fill
  ctx.fill()
  if (ring) {
    ctx.strokeStyle = ring
    ctx.lineWidth = 1.2
    ctx.stroke()
    ctx.lineWidth = 1
  }
}

function hexAlpha(hex: string, alpha: number): string {
  const n = parseInt(hex.slice(1), 16)
  const r = (n >> 16) & 255
  const g = (n >> 8) & 255
  const b = n & 255
  return `rgba(${r},${g},${b},${alpha})`
}

function roundRect(ctx: CanvasRenderingContext2D, x: number, y: number, w: number, h: number, r: number) {
  ctx.beginPath()
  ctx.moveTo(x + r, y)
  ctx.lineTo(x + w - r, y)
  ctx.quadraticCurveTo(x + w, y, x + w, y + r)
  ctx.lineTo(x + w, y + h - r)
  ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h)
  ctx.lineTo(x + r, y + h)
  ctx.quadraticCurveTo(x, y + h, x, y + h - r)
  ctx.lineTo(x, y + r)
  ctx.quadraticCurveTo(x, y, x + r, y)
  ctx.closePath()
}
