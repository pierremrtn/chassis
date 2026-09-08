import { AlignLeft } from 'lucide-react'
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react'

import { describeEvent, flowKindClass, searchTextOf } from '../../model/describe'
import { flowOfEvent, vmKey } from '../../model/session'
import { useStore, type EventsTab } from '../../store/store'
import { formatClockShort, formatCount, formatDuration } from '../../trace/time'
import type { TraceEvent } from '../../trace/types.gen'
import { Band } from '../bands/Band'
import './events.css'

const ROW_H = 30
const OVERSCAN = 12
const TABS: { id: EventsTab; label: string }[] = [
  { id: 'log', label: 'Log' },
  { id: 'flow', label: 'Flow' },
  { id: 'state', label: 'State' },
  { id: 'errors', label: 'Errors' },
]

const FLOW_KINDS = new Set<TraceEvent['kind']>([
  'dispatchRequested',
  'policyOutcome',
  'dispatchSent',
  'resultReceived',
  'watchStarted',
  'watchEmission',
  'watchEnded',
])
const STATE_KINDS = new Set<TraceEvent['kind']>(['stateChanged', 'eventSent', 'viewModelCreated', 'viewModelDisposed'])

export function EventsBand() {
  const model = useStore((s) => s.model)!
  const version = useStore((s) => s.modelVersion)
  const layout = useStore((s) => s.bands.events)
  const toggleBand = useStore((s) => s.toggleBand)
  const maximizeBand = useStore((s) => s.maximizeBand)
  const filters = useStore((s) => s.filters)
  const setFilters = useStore((s) => s.setFilters)
  const selection = useStore((s) => s.selection)
  const select = useStore((s) => s.select)
  const playhead = useStore((s) => s.playhead)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const recording = useStore((s) => s.recording)
  const appConnected = useStore((s) => s.appConnected)
  const setHoveredFlow = useStore((s) => s.setHoveredFlow)

  const rows = useMemo(() => {
    void version
    const q = filters.search.trim().toLowerCase()
    const out: { event: TraceEvent; d: ReturnType<typeof describeEvent> }[] = []
    for (const event of model.events) {
      if (filters.eventsTab === 'flow' && !FLOW_KINDS.has(event.kind)) continue
      if (filters.eventsTab === 'state' && !STATE_KINDS.has(event.kind)) continue
      if (filters.vmKey) {
        const flow = flowOfEvent(model, event)
        const key = 'vm' in event && event.vm ? vmKey(event.vm) : flow ? vmKey(flow.vm) : null
        if (key !== filters.vmKey) continue
      }
      if (filters.eventsTab === 'errors') {
        if (event.kind !== 'resultReceived' && event.kind !== 'watchEmission') continue
      }
      const d = describeEvent(model, event)
      if (filters.eventsTab === 'errors' && !d.isError) continue
      if (q && !searchTextOf(event, d).includes(q)) continue
      out.push({ event, d })
    }
    return out
  }, [model, version, filters.eventsTab, filters.vmKey, filters.search])

  const errorCount = model.errors.length
  const selectedSeq = selection?.type === 'event' ? selection.seq : null
  const selectedFlow = selection?.type === 'flow' ? selection.id : selection?.type === 'event' ? (flowOfEvent(model, model.events.find((e) => e.seq === selection.seq)!)?.id ?? null) : null

  // Virtualization.
  const scroller = useRef<HTMLDivElement>(null)
  const [scrollTop, setScrollTop] = useState(0)
  const [height, setHeight] = useState(300)
  const stickToBottom = useRef(true)
  useLayoutEffect(() => {
    const el = scroller.current
    if (!el) return
    const ro = new ResizeObserver(() => setHeight(el.clientHeight))
    ro.observe(el)
    setHeight(el.clientHeight)
    return () => ro.disconnect()
  }, [])
  const onScroll = () => {
    const el = scroller.current
    if (!el) return
    setScrollTop(el.scrollTop)
    stickToBottom.current = el.scrollTop + el.clientHeight >= el.scrollHeight - ROW_H
  }
  // Live: keep the newest row in view while the user is at the bottom.
  useEffect(() => {
    const el = scroller.current
    if (el && recording && appConnected && stickToBottom.current && !filters.followPlayhead) {
      el.scrollTop = el.scrollHeight
    }
  }, [rows.length, recording, appConnected, filters.followPlayhead])
  // Follow the playhead: scroll to the last event at or before it.
  useEffect(() => {
    const el = scroller.current
    if (!el || !filters.followPlayhead || playhead === null) return
    let idx = 0
    for (let i = 0; i < rows.length; i++) {
      if (rows[i]!.event.t <= playhead) idx = i
      else break
    }
    const target = idx * ROW_H - el.clientHeight / 2
    el.scrollTop = Math.max(0, target)
  }, [playhead, filters.followPlayhead, rows])
  // Keep the selected row visible when selection changes elsewhere.
  useEffect(() => {
    const el = scroller.current
    if (!el || selectedSeq === null) return
    const idx = rows.findIndex((r) => r.event.seq === selectedSeq)
    if (idx === -1) return
    const top = idx * ROW_H
    if (top < el.scrollTop || top + ROW_H > el.scrollTop + el.clientHeight) {
      el.scrollTop = Math.max(0, top - el.clientHeight / 2)
    }
  }, [selectedSeq, rows])

  // The remembered scrollTop may exceed what the (now shorter) list allows:
  // the browser clamps the element silently, so clamp here too.
  const top = Math.min(scrollTop, Math.max(0, rows.length * ROW_H - height))
  const first = Math.max(0, Math.floor(top / ROW_H) - OVERSCAN)
  const last = Math.min(rows.length, Math.ceil((top + height) / ROW_H) + OVERSCAN)
  const visible = rows.slice(first, last)

  return (
    <Band
      icon={<AlignLeft />}
      title="Events"
      meta={
        <>
          <b>{formatCount(rows.length)}</b>
          {rows.length !== model.events.length ? ` of ${formatCount(model.events.length)}` : ' in session'}
          {filters.followPlayhead ? ' · following the playhead' : ''}
          {filters.vmKey ? ` · ${filters.vmKey.split('#')[0]}` : ''}
        </>
      }
      collapsedMeta={`${formatCount(model.events.length)} events · ${errorCount} ${errorCount === 1 ? 'error' : 'errors'}`}
      actions={
        <>
          <button
            className={`pill${filters.followPlayhead ? ' on' : ''}`}
            onClick={() => setFilters({ followPlayhead: !filters.followPlayhead })}
            title="Scroll the log with the timeline playhead"
          >
            Follow <b>{filters.followPlayhead ? 'playhead' : 'live'}</b>
          </button>
          <div className="tabs">
            {TABS.map((t) => (
              <button
                key={t.id}
                className={filters.eventsTab === t.id ? 'on' : ''}
                onClick={() => setFilters({ eventsTab: t.id })}
              >
                {t.label}
                {t.id === 'errors' && errorCount > 0 && <span className="tabs__count k-error">{errorCount}</span>}
              </button>
            ))}
          </div>
        </>
      }
      layout={layout}
      onToggle={() => toggleBand('events')}
      onMaximize={() => maximizeBand(layout.maximized ? null : 'events')}
    >
      <div className="events">
        <div className="events__head">
          <span>Time</span>
          <span>Subject</span>
          <span>Event</span>
          <span>Flow</span>
          <span>Source</span>
          <span className="right">Duration</span>
        </div>
        <div className="events__scroll" ref={scroller} onScroll={onScroll}>
          {rows.length === 0 ? (
            <div className="empty">
              <h3>No events{filters.search ? ` match “${filters.search}”` : ''}</h3>
              <p>
                {model.events.length === 0
                  ? 'Waiting for the app to dispatch.'
                  : 'Try another tab, clear the search, or release the ViewModel filter (esc).'}
              </p>
            </div>
          ) : (
            <div className="events__spacer" style={{ height: rows.length * ROW_H }}>
              {visible.map(({ event, d }, i) => {
                const idx = first + i
                const isSelected = event.seq === selectedSeq
                const inFlow = selectedFlow !== null && d.flowId === selectedFlow
                return (
                  <div
                    key={event.seq}
                    className={`events__row${isSelected ? ' selected' : ''}${d.isError ? ' error' : ''}${inFlow && !isSelected ? ' inflow' : ''}`}
                    style={{ top: idx * ROW_H }}
                    onClick={() => {
                      select({ type: 'event', seq: event.seq })
                      setPlayhead(event.t)
                    }}
                    onMouseEnter={() => setHoveredFlow(d.flowId)}
                    onMouseLeave={() => setHoveredFlow(null)}
                  >
                    <span className="mono muted">{formatClockShort(event.t)}</span>
                    <span className="mono events__subject" title={d.subject}>
                      <span className={`swatch ${d.flow ? flowKindClass(d.flow) : d.kindClass}`} />
                      {d.subject}
                    </span>
                    <span className="mono events__kind" title={`${event.kind}${d.detail ? ` · ${d.detail}` : ''}`}>
                      <span className={d.isError ? 'k-error' : d.kindClass}>{event.kind}</span>
                      {d.detail && <span className="dim events__detail"> · {d.detail}</span>}
                    </span>
                    <span className="mono dim">{d.flowId !== null ? `#${d.flowId}` : ''}</span>
                    <span className="mono dim events__owner" title={d.owner}>
                      {d.owner}
                    </span>
                    <span className={`mono right ${d.isError ? 'k-error' : 'k-success'}`}>
                      {d.durationUs !== null ? formatDuration(d.durationUs) : ''}
                    </span>
                  </div>
                )
              })}
            </div>
          )}
        </div>
      </div>
    </Band>
  )
}
