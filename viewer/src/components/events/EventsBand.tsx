import { AlignLeft, Filter, X } from 'lucide-react'
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties } from 'react'

import { describeEvent, flowKindClass, searchTextOf } from '../../model/describe'
import { flowOfEvent } from '../../model/session'
import { useStore, type EventsTab } from '../../store/store'
import { formatClockShort, formatDuration } from '../../trace/time'
import type { TraceEvent } from '../../trace/types.gen'
import { Band } from '../bands/Band'
import { HelpTip } from '../help/HelpTip'
import { outcomeHelp, policyHelp } from '../help/policyHelp'
import { OverlayScrollbar } from '../scroll/OverlayScrollbar'
import { inLog, logDetail } from './logRows'
import { EventSymbol, eventLabel } from './EventSymbol'
import './events.css'

const ROW_H = 44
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
  // Live events reach the view unless a recording was stopped.
  const following = useStore((s) => s.recorder !== 'stopped')
  const appConnected = useStore((s) => s.appConnected)
  const setHoveredFlow = useStore((s) => s.setHoveredFlow)
  const focusEvent = useStore((s) => s.focusEvent)
  const setLogEvents = useStore((s) => s.setLogEvents)

  const rows = useMemo(() => {
    void version
    const q = filters.subject?.toLowerCase() ?? ''
    const out: { event: TraceEvent; d: ReturnType<typeof describeEvent>; detail: string }[] = []
    for (const event of model.events) {
      // The log tells the story; the other tabs unfold every event of their kind.
      if (filters.eventsTab === 'log' && !inLog(model, event)) continue
      if (filters.eventsTab === 'flow' && !FLOW_KINDS.has(event.kind)) continue
      if (filters.eventsTab === 'state' && !STATE_KINDS.has(event.kind)) continue
      if (filters.eventsTab === 'errors') {
        if (event.kind !== 'resultReceived' && event.kind !== 'watchEmission' && event.kind !== 'uncaughtError') continue
      }
      const d = describeEvent(model, event)
      if (filters.eventsTab === 'errors' && !d.isError) continue
      if (q && !searchTextOf(event, d).includes(q)) continue
      out.push({ event, d, detail: logDetail(model, event, d) })
    }
    return out
  }, [model, version, filters.eventsTab, filters.subject])

  // What ↓ / ↑ and the transport step through: these rows, in this order.
  useEffect(() => {
    setLogEvents(rows.map(({ event }) => ({ seq: event.seq, t: event.t })))
  }, [rows, setLogEvents])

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
    // Collapsing unmounts the scrollport. Its replacement starts at zero;
    // reattach observation and discard the old virtualized scroll offset.
    setScrollTop(el.scrollTop)
    return () => ro.disconnect()
  }, [layout.collapsed])
  const onScroll = () => {
    const el = scroller.current
    if (!el) return
    setScrollTop(el.scrollTop)
    stickToBottom.current = el.scrollTop + el.clientHeight >= el.scrollHeight - ROW_H
  }
  // Live at the edge: keep the newest row in view while the user is at the bottom.
  useEffect(() => {
    const el = scroller.current
    if (el && following && appConnected && stickToBottom.current && playhead === null) {
      el.scrollTop = el.scrollHeight
    }
  }, [rows.length, following, appConnected, playhead, layout.collapsed])
  // The timeline is the time control: the row at the playhead stays in view.
  useEffect(() => {
    const el = scroller.current
    if (!el || playhead === null) return
    let idx = -1
    for (let i = 0; i < rows.length; i++) {
      if (rows[i]!.event.t <= playhead) idx = i
      else break
    }
    if (idx === -1) return
    const top = idx * ROW_H
    if (top < el.scrollTop || top + ROW_H > el.scrollTop + el.clientHeight) {
      el.scrollTop = Math.max(0, top - el.clientHeight / 2)
    }
  }, [playhead, rows, layout.collapsed])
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
  }, [selectedSeq, rows, layout.collapsed])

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
      meta={`${rows.length.toLocaleString('en-US')} shown`}
      actions={
        <>
          {filters.subject && (
            <button className="pill on events__filter" onClick={() => setFilters({ subject: null })} title="Show all events">
              <Filter /> <b>{filters.subject}</b> <X />
            </button>
          )}
          <div className="tabs">
            {TABS.map((t) => (
              <button
                key={t.id}
                className={filters.eventsTab === t.id ? 'on' : ''}
                aria-pressed={filters.eventsTab === t.id}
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
      <div className="events" style={{ '--event-row-h': `${ROW_H}px` } as CSSProperties}>
        <div className="events__head">
          <span>Time</span>
          <span>Subject</span>
          <span>Event</span>
          <span title="Dispatch number: every run, read, or watch gets one; the events of one dispatch share it">Dispatch</span>
          <span className="right">Duration</span>
        </div>
        <div
          className="events__scroll"
          ref={scroller}
          onScroll={onScroll}
          onClick={(e) => {
            // Empty area (no row under the pointer): clear the selection.
            const target = e.target as HTMLElement
            if (target === e.currentTarget || target.classList.contains('events__spacer')) select(null)
          }}
        >
          <OverlayScrollbar scroller={scroller} />
          {rows.length === 0 ? (
            <div className="empty">
              <h3>No events{filters.subject ? ` concern ${filters.subject}` : ''}</h3>
              <p>
                {model.events.length === 0
                  ? 'Waiting for the app to dispatch.'
                  : filters.subject
                    ? 'Try another tab or lift the filter.'
                    : 'Try another tab.'}
              </p>
            </div>
          ) : (
            <div className="events__spacer" style={{ height: rows.length * ROW_H }}>
              {visible.map(({ event, d, detail }, i) => {
                const idx = first + i
                const isSelected = event.seq === selectedSeq
                const inFlow = selectedFlow !== null && d.flowId === selectedFlow
                const future = playhead !== null && event.t > playhead
                const help = event.kind === 'policyOutcome'
                  ? outcomeHelp(event.decision, d.flow, event.winnerDispatchId)
                  : event.kind === 'dispatchRequested'
                    ? policyHelp(event.policy, d.flow)
                    : event.kind === 'dispatchSent' && d.flow?.policy ? policyHelp(d.flow.policy, d.flow) : null
                const shownDetail = event.kind === 'policyOutcome'
                  ? `${help!.summary}${event.winnerDispatchId === undefined ? '' : ` · winner #${event.winnerDispatchId}`}`
                  : detail
                return (
                  <div
                    key={event.seq}
                    className={`events__row${isSelected ? ' selected' : ''}${d.isError ? ' error' : ''}${inFlow && !isSelected ? ' inflow' : ''}${future ? ' future' : ''}`}
                    style={{ top: idx * ROW_H }}
                    onClick={() => {
                      if (isSelected) {
                        select(null)
                        return
                      }
                      select({ type: 'event', seq: event.seq })
                      setPlayhead(event.t)
                    }}
                    onDoubleClick={() => focusEvent(event.seq)}
                    onMouseEnter={() => setHoveredFlow(d.flowId)}
                    onMouseLeave={() => setHoveredFlow(null)}
                  >
                    <span className="mono muted events__time">{formatClockShort(event.t)}</span>
                    <span className="events__subject" title={[d.subject, d.owner].filter(Boolean).join(' · ')}>
                      <span className={`swatch ${d.flow ? flowKindClass(d.flow) : d.kindClass}`} />
                      <span className="events__text">
                        <span className="mono events__name">{d.subject}</span>
                        {d.owner && d.owner !== d.subject && <span className="events__owner">{d.owner}</span>}
                      </span>
                    </span>
                    <span className="events__text" title={help ? undefined : `${event.kind}${detail ? ` · ${detail}` : ''}`}>
                      <span className={`events__kind ${d.isError ? 'k-error' : d.kindClass}`}>
                        <EventSymbol kind={event.kind} error={d.isError} />
                        {help ? (
                          <HelpTip info={help}>{event.kind === 'policyOutcome' ? `Policy · ${event.decision}` : eventLabel(event.kind)}</HelpTip>
                        ) : eventLabel(event.kind)}
                      </span>
                      {shownDetail && <span className="mono events__detail" title={detail}>{shownDetail}</span>}
                    </span>
                    <span className="events__dispatch">
                      {d.flowId !== null && <span className="mono">#{d.flowId}</span>}
                    </span>
                    <span className={`mono right ${d.isError ? 'k-error' : 'dim'}`}>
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
