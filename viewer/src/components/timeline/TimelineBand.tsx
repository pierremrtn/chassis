import { Activity, ZoomIn, ZoomOut } from 'lucide-react'
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'

import { tracksOf, type Flow, type SessionModel, type Track } from '../../model/session'
import { useStore } from '../../store/store'
import { formatClock, formatDuration, formatTick } from '../../trace/time'
import { Band } from '../bands/Band'
import './timeline.css'

const GUTTER = 224
const RULER_H = 26
const ROW_H = 84
const LANE_Y = 8
const LANE_H = 20
const SUB_Y = 31
const SUB_H = 14
const BADGE_Y = 49
const TICK_Y = 64
const TICK_H = 12
const MIN_WINDOW = 20_000 // 20 ms
const ZOOM_PRESETS: { label: string; us: number | 'all' }[] = [
  { label: '2 s', us: 2_000_000 },
  { label: '5 s', us: 5_000_000 },
  { label: '12 s', us: 12_000_000 },
  { label: '30 s', us: 30_000_000 },
  { label: '1 min', us: 60_000_000 },
  { label: '5 min', us: 300_000_000 },
  { label: 'all', us: 'all' },
]

interface Hit {
  kind: 'flow'
  flow: Flow
  track: Track
  x: number
  y: number
}

function colorOf(flow: Flow): string {
  return flow.kind === 'command' ? '#e2a640' : flow.kind === 'read' ? '#4f8ff0' : '#9d6ef2'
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
  const vmKey = useStore((s) => s.filters.vmKey)
  const setFilters = useStore((s) => s.setFilters)
  const recording = useStore((s) => s.recording)
  const appConnected = useStore((s) => s.appConnected)
  const source = useStore((s) => s.source)

  const tracks = useMemo(() => {
    void version
    const all = tracksOf(model)
    return vmKey ? all.filter((t) => t.key === vmKey) : all
  }, [model, version, vmKey])

  // Viewport in microseconds. A recording opens on the whole session; a
  // session being followed live switches to a 30 s window at the live edge
  // (the whole-session view flattens a long run to pixels) — unless the
  // user already picked a zoom.
  const followLive = source?.kind === 'live' && appConnected && recording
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
  const [cursor, setCursor] = useState<{ x: number; y: number } | null>(null)
  const dragging = useRef<'playhead' | null>(null)

  const endT = Math.max(model.endT, 1_000_000)
  const span = window_ === 'all' ? endT * 1.02 : window_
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
      stickToBottom.current = el.scrollTop + el.clientHeight >= el.scrollHeight - ROW_H / 2
    }
    el.addEventListener('scroll', onScroll)
    return () => el.removeEventListener('scroll', onScroll)
  }, [])
  useEffect(() => {
    const el = scrollRef.current
    if (el && followLive && stickToBottom.current) el.scrollTop = el.scrollHeight
  }, [trackCount, followLive])

  const selectedFlowId =
    selection?.type === 'flow'
      ? selection.id
      : selection?.type === 'event'
        ? (() => {
            const ev = model.events.find((e) => e.seq === selection.seq)
            return ev && 'dispatchId' in ev ? (ev.dispatchId ?? null) : null
          })()
        : null

  // Hit boxes computed during draw.
  const hits = useRef<Hit[]>([])
  const hitsRect = useMemo(() => new Map<number, [number, number, number, number]>(), [])

  // ── Draw ──────────────────────────────────────────────────────────────
  useEffect(() => {
    const canvas = canvasRef.current
    if (!canvas) return
    const dpr = window.devicePixelRatio || 1
    const totalH = RULER_H + Math.max(tracks.length, 1) * ROW_H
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
    const mono = `${css.getPropertyValue('--fs-mono') || '12px'} ${css.getPropertyValue('--font-mono') || 'monospace'}`
    const ui = `11px ${css.getPropertyValue('--font-ui') || 'sans-serif'}`
    hits.current = []
    hitsRect.clear()

    // Grid + ruler.
    const niceStep = (() => {
      const target = span / Math.max(4, plotW / 110)
      const steps = [
        1000, 2000, 5000, 10_000, 20_000, 50_000, 100_000, 200_000, 500_000, 1_000_000, 2_000_000, 5_000_000,
        10_000_000, 30_000_000, 60_000_000, 120_000_000, 300_000_000, 600_000_000,
      ]
      return steps.find((s) => s >= target) ?? steps[steps.length - 1]!
    })()
    ctx.fillStyle = '#0d0f16'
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
      ctx.fillStyle = '#6b7389'
      ctx.fillText(formatTick(t), x + 5, RULER_H / 2)
    }
    ctx.strokeStyle = '#1d2130'
    ctx.beginPath()
    ctx.moveTo(0, RULER_H + 0.5)
    ctx.lineTo(W, RULER_H + 0.5)
    ctx.stroke()

    // Tracks.
    tracks.forEach((track, i) => {
      const top = RULER_H + i * ROW_H
      ctx.strokeStyle = '#1d2130'
      ctx.beginPath()
      ctx.moveTo(0, top + ROW_H + 0.5)
      ctx.lineTo(W, top + ROW_H + 0.5)
      ctx.stroke()
      // Life span shading (before creation / after disposal).
      if (track.createdAt !== undefined && track.createdAt > t0) {
        ctx.fillStyle = 'rgba(255,255,255,0.015)'
        ctx.fillRect(GUTTER, top, Math.min(xOf(track.createdAt), W) - GUTTER, ROW_H)
      }
      if (track.disposedAt !== undefined && track.disposedAt < t1) {
        ctx.fillStyle = 'rgba(255,255,255,0.015)'
        ctx.fillRect(Math.max(GUTTER, xOf(track.disposedAt)), top, W, ROW_H)
      }
      if (track.flows.length === 0 && track.states.length <= 1) {
        ctx.fillStyle = '#3a4056'
        ctx.font = ui
        ctx.fillText('no events recorded', GUTTER + 12, top + ROW_H / 2)
        ctx.font = mono
      }

      // Watches first (underneath).
      for (const flow of track.flows) {
        if (flow.kind !== 'watch') continue
        const start = flow.requestedAt
        const end = flow.endedAt ?? (followLive ? model.endT : Math.max(model.endT, flow.requestedAt))
        if (end < t0 || start > t1) continue
        const x0 = Math.max(GUTTER, xOf(start))
        const x1 = Math.min(W, xOf(end))
        const selected = flow.id === selectedFlowId
        const hov = flow.id === hoveredFlow
        ctx.fillStyle = selected ? 'rgba(157,110,242,0.28)' : hov ? 'rgba(157,110,242,0.2)' : 'rgba(157,110,242,0.12)'
        ctx.fillRect(x0, top + LANE_Y, Math.max(2, x1 - x0), LANE_H)
        ctx.strokeStyle = flow.error ? '#ee5566' : selected ? '#c6a8ff' : 'rgba(157,110,242,0.7)'
        ctx.lineWidth = selected ? 1.5 : 1
        ctx.strokeRect(x0 + 0.5, top + LANE_Y + 0.5, Math.max(2, x1 - x0) - 1, LANE_H - 1)
        ctx.lineWidth = 1
        // Emissions as ticks inside the bar.
        for (const em of flow.emissions) {
          if (em.t < t0 || em.t > t1) continue
          const x = xOf(em.t)
          ctx.strokeStyle = em.state.$type.startsWith('AsyncError') ? '#ee5566' : '#c6a8ff'
          ctx.beginPath()
          ctx.moveTo(Math.round(x) + 0.5, top + LANE_Y + 3)
          ctx.lineTo(Math.round(x) + 0.5, top + LANE_Y + LANE_H - 3)
          ctx.stroke()
        }
        const label = `watchStarted · ${flow.messageType} #${flow.id}`
        ctx.fillStyle = '#d9cbff'
        ctx.font = mono
        if (x1 - x0 > 60) {
          ctx.save()
          ctx.beginPath()
          ctx.rect(x0, top + LANE_Y, x1 - x0, LANE_H)
          ctx.clip()
          ctx.fillText(label, x0 + 8, top + LANE_Y + LANE_H / 2)
          ctx.restore()
        }
        hits.current.push({ kind: 'flow', flow, track, x: x0, y: top + LANE_Y })
        hitsRect.set(flow.id, [x0, top + LANE_Y, x1, top + LANE_Y + LANE_H])
      }

      // Runs / reads: spans in lane A, overlapping ones spill to the sub lane.
      let laneAEnd = -Infinity
      const runs = track.flows.filter((f) => f.kind !== 'watch').sort((a, b) => a.requestedAt - b.requestedAt)
      for (const flow of runs) {
        const start = flow.sentAt ?? flow.requestedAt
        const end =
          flow.resultAt ?? flow.endedAt ?? (flow.status === 'inflight' || flow.status === 'requested' ? model.endT : start)
        const visibleEnd = Math.max(end, start + 1)
        if (visibleEnd < t0 || flow.requestedAt > t1) continue
        const color = colorOf(flow)
        const selected = flow.id === selectedFlowId
        const hov = flow.id === hoveredFlow
        const sub = start < laneAEnd
        const y = sub ? top + SUB_Y : top + LANE_Y
        const h = sub ? SUB_H : LANE_H
        if (!sub) laneAEnd = visibleEnd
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
          ctx.strokeStyle = '#e8c84a'
          ctx.strokeRect(Math.round(x) - 2.5, y + h / 2 - 4.5, 5, 9)
          hits.current.push({ kind: 'flow', flow, track, x, y })
          hitsRect.set(flow.id, [x - 4, y, x + 4, y + h])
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
          ctx.font = sub ? `11px ${css.getPropertyValue('--font-mono')}` : mono
          ctx.fillText(flow.messageType, x0 + 6, y + h / 2)
          ctx.restore()
        }
        hits.current.push({ kind: 'flow', flow, track, x: x0, y })
        hitsRect.set(flow.id, [x0, y, x0 + w, y + h])
      }

      // Policy badges under the lanes.
      ctx.font = `10.5px ${css.getPropertyValue('--font-mono')}`
      const badges: { t: number; text: string; flow: Flow }[] = []
      let debounceRun: { t: number; count: number; flow: Flow } | null = null
      for (const flow of runs) {
        if (flow.decision === 'dropped') {
          badges.push({ t: flow.requestedAt, text: `dropped #${flow.id} → winner #${flow.winnerDispatchId ?? '?'}`, flow })
        } else if (flow.invalidation === 'superseded') {
          badges.push({ t: flow.resultAt ?? flow.requestedAt, text: 'superseded', flow })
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
      let lastBadgeEnd = -Infinity
      for (const b of badges.sort((a, c) => a.t - c.t)) {
        if (b.t < t0 || b.t > t1) continue
        let x = xOf(b.t)
        const tw = ctx.measureText(b.text).width + 12
        if (x < lastBadgeEnd + 4) x = lastBadgeEnd + 4
        ctx.fillStyle = 'rgba(232,200,74,0.12)'
        ctx.strokeStyle = 'rgba(232,200,74,0.7)'
        roundRect(ctx, x, top + BADGE_Y, tw, 15, 3)
        ctx.fill()
        ctx.stroke()
        ctx.fillStyle = '#f0d96a'
        ctx.fillText(b.text, x + 6, top + BADGE_Y + 7.5)
        lastBadgeEnd = x + tw
      }

      // State change ticks + sent events.
      ctx.font = mono
      for (const s of track.states) {
        if (s.t < t0 || s.t > t1) continue
        const x = Math.round(xOf(s.t)) + 0.5
        ctx.strokeStyle = '#4fd3e2'
        ctx.beginPath()
        ctx.moveTo(x, top + TICK_Y)
        ctx.lineTo(x, top + TICK_Y + TICK_H)
        ctx.stroke()
      }
      for (const e of track.sentEvents) {
        if (e.t < t0 || e.t > t1) continue
        const x = Math.round(xOf(e.t))
        ctx.fillStyle = '#7c82f2'
        ctx.beginPath()
        ctx.moveTo(x, top + TICK_Y + TICK_H + 2)
        ctx.lineTo(x - 3, top + TICK_Y + TICK_H + 7)
        ctx.lineTo(x + 3, top + TICK_Y + TICK_H + 7)
        ctx.closePath()
        ctx.fill()
      }
    })

    // Playhead.
    const ph = playhead ?? (followLive ? model.endT : null)
    if (ph !== null && ph >= t0 && ph <= t1) {
      const x = Math.round(xOf(ph)) + 0.5
      ctx.strokeStyle = playhead === null ? 'rgba(255,255,255,0.35)' : '#f1f3f8'
      ctx.beginPath()
      ctx.moveTo(x, 0)
      ctx.lineTo(x, H)
      ctx.stroke()
      ctx.fillStyle = playhead === null ? 'rgba(255,255,255,0.25)' : '#e4e7ef'
      roundRect(ctx, x - 14, 4, 28, RULER_H - 8, 4)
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
  }, [tracks, size, t0, span, plotW, xOf, playhead, selectedFlowId, hoveredFlow, followLive, model, version, hitsRect, t1])

  const hitTest = (x: number, y: number): Hit | null => {
    for (const [id, [x0, y0, x1, y1]] of hitsRect) {
      if (x >= x0 - 2 && x <= x1 + 2 && y >= y0 && y <= y1) {
        const h = hits.current.find((hh) => hh.flow.id === id)
        if (h) return h
      }
    }
    return null
  }

  const localPoint = (e: React.MouseEvent) => {
    const rect = canvasRef.current!.getBoundingClientRect()
    return { x: e.clientX - rect.left, y: e.clientY - rect.top }
  }

  const onMouseMove = (e: React.MouseEvent) => {
    const p = localPoint(e)
    if (dragging.current === 'playhead') {
      setPlayhead(Math.max(0, Math.min(endT, tOf(p.x))))
      return
    }
    if (p.x < GUTTER) {
      setHover(null)
      setHoveredFlow(null)
      return
    }
    const hit = hitTest(p.x, p.y)
    setHover(hit)
    setCursor({ x: e.clientX, y: e.clientY })
    setHoveredFlow(hit?.flow.id ?? null)
  }

  const onMouseDown = (e: React.MouseEvent) => {
    const p = localPoint(e)
    if (p.x < GUTTER) return
    const hit = hitTest(p.x, p.y)
    if (hit) {
      select({ type: 'flow', id: hit.flow.id })
      setPlayhead(hit.flow.requestedAt)
      return
    }
    dragging.current = 'playhead'
    setPlayhead(Math.max(0, Math.min(endT, tOf(p.x))))
    const onUp = () => {
      dragging.current = null
      window.removeEventListener('mouseup', onUp)
    }
    window.addEventListener('mouseup', onUp)
  }

  const onWheel = (e: React.WheelEvent) => {
    if (e.ctrlKey || e.metaKey) {
      e.preventDefault()
      const p = localPoint(e)
      const anchorT = tOf(Math.max(GUTTER, p.x))
      const factor = e.deltaY > 0 ? 1.2 : 1 / 1.2
      const next = Math.max(MIN_WINDOW, Math.min(endT * 1.02, span * factor))
      const ratio = (anchorT - t0) / span
      setWindow(next >= endT * 1.02 ? 'all' : next)
      setT0(Math.max(0, anchorT - ratio * next))
    } else if (Math.abs(e.deltaX) > Math.abs(e.deltaY) || e.shiftKey) {
      if (window_ === 'all') return
      const delta = (e.deltaX || e.deltaY) * (span / plotW)
      setT0(Math.max(0, Math.min(endT - span * 0.2, t0 + delta)))
    }
  }

  const zoomBy = (factor: number) => {
    const center = playhead ?? t0 + span / 2
    const next = Math.max(MIN_WINDOW, Math.min(endT * 1.02, span * factor))
    setWindow(next >= endT * 1.02 ? 'all' : next)
    setT0(Math.max(0, center - next / 2))
  }

  const trackCountText = `${tracks.length} ${tracks.length === 1 ? 'track' : 'tracks'}`
  const hoverFlow = hover?.flow

  return (
    <Band
      icon={<Activity />}
      title="Timeline"
      meta={
        <>
          <b>{trackCountText}</b> · {formatClock(playhead ?? model.endT)}
          {vmKey ? ` · filtered to ${vmKey.split('#')[0]}` : ''}
        </>
      }
      collapsedMeta={`${trackCountText} · ${window_ === 'all' ? 'whole session' : `${formatDuration(span)} window`} · playhead ${formatClock(playhead ?? model.endT)}`}
      actions={
        <>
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
            </select>
          </label>
          <button className="btn ghost small" onClick={() => zoomBy(1 / 1.6)} title="Zoom in (⌘ + wheel)">
            <ZoomIn />
          </button>
          <button className="btn ghost small" onClick={() => zoomBy(1.6)} title="Zoom out">
            <ZoomOut />
          </button>
          {vmKey && (
            <button className="pill on" onClick={() => setFilters({ vmKey: null })}>
              Filter <b>{vmKey.split('#')[0]}</b> ×
            </button>
          )}
        </>
      }
      layout={layout}
      onToggle={() => toggleBand('timeline')}
      onMaximize={() => maximizeBand(layout.maximized ? null : 'timeline')}
    >
      <div className="timeline" ref={wrapRef}>
        <div className="timeline__scroll" ref={scrollRef}>
          <div className="timeline__labels" style={{ top: RULER_H }}>
            {tracks.map((track) => (
              <TrackLabel key={track.key} track={track} />
            ))}
            {tracks.length === 0 && <div className="muted timeline__none">No ViewModel observed yet.</div>}
          </div>
          <canvas
            ref={canvasRef}
            className="timeline__canvas"
            onMouseMove={onMouseMove}
            onMouseLeave={() => {
              setHover(null)
              setHoveredFlow(null)
            }}
            onMouseDown={onMouseDown}
            onWheel={onWheel}
          />
        </div>
        {hoverFlow && cursor && <FlowTooltip flow={hoverFlow} model={model} at={cursor} />}
      </div>
    </Band>
  )
}

function TrackLabel({ track }: { track: Track }) {
  const select = useStore((s) => s.select)
  const selection = useStore((s) => s.selection)
  const selected = selection?.type === 'vm' && selection.key === track.key
  const parts: string[] = []
  if (track.stats.dispatches) parts.push(`${track.stats.dispatches} ${track.stats.dispatches === 1 ? 'dispatch' : 'dispatches'}`)
  if (track.stats.errors) parts.push(`${track.stats.errors} ${track.stats.errors === 1 ? 'error' : 'errors'}`)
  if (track.stats.debounced) parts.push(`${track.stats.debounced} debounced`)
  if (track.stats.watches && !track.stats.dispatches) parts.push(`${track.stats.watches} watch`)
  const stateChanges = Math.max(0, track.states.length - 1)
  if (stateChanges) parts.push(`${stateChanges} state ${stateChanges === 1 ? 'change' : 'changes'}`)
  if (track.sentEvents.length) parts.push(`${track.sentEvents.length} ${track.sentEvents.length === 1 ? 'event' : 'events'}`)
  return (
    <button
      className={`timeline__label${selected ? ' selected' : ''}`}
      style={{ height: ROW_H }}
      onClick={() => select({ type: 'vm', key: track.key })}
      title={`${track.vm.type} #${track.vm.id}`}
    >
      <span className="mono k-vm timeline__label-name">
        {track.vm.type}
        <span className="muted"> #{track.vm.id}</span>
      </span>
      <span className="timeline__label-sub muted">{parts.length ? parts.join(' · ') : 'no events recorded'}</span>
      {track.disposedAt !== undefined && <span className="timeline__label-sub muted">disposed {formatClock(track.disposedAt).slice(3)}</span>}
    </button>
  )
}

function FlowTooltip({ flow, model, at }: { flow: Flow; model: SessionModel; at: { x: number; y: number } }) {
  void model
  const lines: string[] = []
  lines.push(`#${flow.id} ${flow.messageType}`)
  lines.push(`${flow.kind} · ${flow.vm.type} · ${flow.status}`)
  if (flow.policy) lines.push(`policy ${flow.policy.type}${flow.policy.debounceMs ? ` ${flow.policy.debounceMs} ms` : ''}${flow.decision ? ` → ${flow.decision}` : ''}`)
  if (flow.handler) lines.push(`handler ${flow.handler}`)
  if (flow.durationUs !== undefined) lines.push(`duration ${formatDuration(flow.durationUs)}`)
  if (flow.kind === 'watch') lines.push(`${flow.emissions.length} emissions${flow.endReason ? ` · ended ${flow.endReason}` : ''}`)
  if (flow.error) lines.push('error')
  const style: React.CSSProperties = { left: at.x + 14, top: at.y + 14 }
  return (
    <div className="timeline__tooltip mono" style={style}>
      {lines.map((l, i) => (
        <div key={i} className={i === 0 ? 'k-' + (flow.kind === 'command' ? 'command' : flow.kind) : flow.error && l === 'error' ? 'k-error' : 'dim'}>
          {l}
        </div>
      ))}
    </div>
  )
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
