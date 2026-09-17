import { AlertTriangle } from 'lucide-react'
import { Fragment, useCallback, useEffect, useRef, useState, type ReactNode } from 'react'

import { useStore, type BandKey, type BandLayout, type Selection, type ViewerMode } from '../store/store'
import { BandErrorBoundary } from './bands/BandErrorBoundary'
import { EventsBand } from './events/EventsBand'
import { Inspector } from './inspector/Inspector'
import { MapBand } from './map/MapBand'
import { TimelineBand } from './timeline/TimelineBand'
import './workspace.css'

// Top to bottom. The timeline sits at the bottom: it is the time control the
// two others follow, and its overview strip stays visible when collapsed.
const ORDER: BandKey[] = ['map', 'events', 'timeline']
/** The bands on screen: the overview is the map alone. */
const orderFor = (mode: ViewerMode): BandKey[] => (mode === 'overview' ? ['map'] : ORDER)
/** Height of a collapsed band: its header, plus the timeline's strip. */
const COLLAPSED_H: Record<BandKey, number> = { map: 34, events: 34, timeline: 34 + 85 }
/** The least a splitter leaves an expanded band: its fixed parts and a sliver of body. */
const minExpandedH = (band: BandKey) => COLLAPSED_H[band] + 46

/**
 * The boundaries (index in ORDER) that carry a splitter, with the expanded
 * pair each one drags: every boundary between two expanded bands, collapsed
 * headers in between included — so both sides of a collapsed header get a
 * splitter, and both resize the same pair.
 */
function splittersOf(bands: Record<BandKey, BandLayout>, order: BandKey[]): { at: number; above: BandKey; below: BandKey }[] {
  const out: { at: number; above: BandKey; below: BandKey }[] = []
  for (let at = 1; at < order.length; at++) {
    const above = order.slice(0, at).reverse().find((k) => !bands[k].collapsed)
    const below = order.slice(at).find((k) => !bands[k].collapsed)
    if (above && below) out.push({ at, above, below })
  }
  return out
}

export function SessionWorkspace() {
  const model = useStore((s) => s.model)
  const loading = useStore((s) => s.loading)
  const error = useStore((s) => s.error)
  const bands = useStore((s) => s.bands)
  const setBandWeight = useStore((s) => s.setBandWeight)
  const mode = useStore((s) => s.mode)
  const selection = useStore((s) => s.selection)
  const inspectorOpen = useStore((s) => s.inspectorOpen && s.selection !== null)
  const source = useStore((s) => s.source)
  const appConnected = useStore((s) => s.appConnected)
  const serverStatus = useStore((s) => s.server.status)
  const closeSession = useStore((s) => s.closeSession)
  const columnRef = useRef<HTMLDivElement>(null)
  const [inspectorW, setInspectorW] = useState(400)
  const [activeSplit, setActiveSplit] = useState<string | null>(null)

  // The inspector slides in when opened on a selection and out when closed
  // or the selection is cleared; while it slides out it still shows the
  // last selection.
  const [panel, setPanel] = useState<'closed' | 'open' | 'closing'>(inspectorOpen ? 'open' : 'closed')
  const lastSelection = useRef<Selection | null>(selection)
  if (selection) lastSelection.current = selection
  useEffect(() => {
    if (inspectorOpen) setPanel('open')
    else setPanel((p) => (p === 'open' ? 'closing' : p))
  }, [inspectorOpen])

  const startSplit = useCallback(
    (above: BandKey, below: BandKey) => (e: React.MouseEvent) => {
      e.preventDefault()
      const column = columnRef.current
      if (!column) return
      const state = useStore.getState().bands
      const order = orderFor(useStore.getState().mode)
      const expanded = order.filter((k) => !state[k].collapsed)
      const totalWeight = expanded.reduce((sum, k) => sum + state[k].weight, 0)
      const collapsedH = order.filter((k) => state[k].collapsed).reduce((sum, k) => sum + COLLAPSED_H[k], 0)
      const usable = column.clientHeight - collapsedH - 5 * splittersOf(state, order).length
      const pxPerWeight = usable / totalWeight
      const startY = e.clientY
      const wAbove = state[above].weight
      const wBelow = state[below].weight
      setActiveSplit(`${above}-${below}`)
      const onMove = (ev: MouseEvent) => {
        const dw = (ev.clientY - startY) / pxPerWeight
        const minAbove = minExpandedH(above) / pxPerWeight
        const minBelow = minExpandedH(below) / pxPerWeight
        const a = Math.max(minAbove, Math.min(wAbove + wBelow - minBelow, wAbove + dw))
        setBandWeight(above, a)
        setBandWeight(below, wAbove + wBelow - a)
      }
      const onUp = () => {
        setActiveSplit(null)
        window.removeEventListener('mousemove', onMove)
        window.removeEventListener('mouseup', onUp)
      }
      window.addEventListener('mousemove', onMove)
      window.addEventListener('mouseup', onUp)
    },
    [setBandWeight],
  )

  const startInspectorSplit = (e: React.MouseEvent) => {
    e.preventDefault()
    const startX = e.clientX
    const startW = inspectorW
    setActiveSplit('inspector')
    const onMove = (ev: MouseEvent) => setInspectorW(Math.max(300, Math.min(720, startW - (ev.clientX - startX))))
    const onUp = () => {
      setActiveSplit(null)
      window.removeEventListener('mousemove', onMove)
      window.removeEventListener('mouseup', onUp)
    }
    window.addEventListener('mousemove', onMove)
    window.addEventListener('mouseup', onUp)
  }

  if (!model) {
    return (
      <div className="empty">
        {loading ? (
          <p>{loading}</p>
        ) : error ? (
          <>
            <h3>Could not open the session</h3>
            <p>{error}</p>
            <button className="btn" onClick={closeSession}>
              Back to sessions
            </button>
          </>
        ) : (
          <>
            <h3>No session open</h3>
            <button className="btn" onClick={closeSession}>
              Back to sessions
            </button>
          </>
        )}
      </div>
    )
  }

  const lostLive = source?.kind === 'live' && !appConnected
  const serverDown = serverStatus !== 'open' && source?.kind === 'live'

  const order = orderFor(mode)
  const splitters = splittersOf(bands, order)
  const bandOf: Record<BandKey, ReactNode> = { map: <MapBand />, events: <EventsBand />, timeline: <TimelineBand /> }
  const shownSelection = selection ?? lastSelection.current

  return (
    <div className="workspace">
      <div className="workspace__bands" ref={columnRef}>
        {(lostLive || serverDown) && (
          <div className="banner error workspace__banner">
            <AlertTriangle />
            <span>
              {serverDown
                ? 'Lost connection to the viewer server — reconnecting. The events already received are kept in memory.'
                : `The app disconnected — ${model.events.length.toLocaleString('en-US')} events already received are kept in memory. It resumes the session if it reconnects.`}
            </span>
          </div>
        )}
        {order.map((k, at) => {
          const sp = splitters.find((s) => s.at === at)
          return (
            <Fragment key={k}>
              {sp && (
                <div
                  className={`splitter${activeSplit === `${sp.above}-${sp.below}` ? ' active' : ''}`}
                  onMouseDown={startSplit(sp.above, sp.below)}
                />
              )}
              <BandErrorBoundary name={k}>{bandOf[k]}</BandErrorBoundary>
            </Fragment>
          )
        })}
      </div>
      {panel === 'open' && (
        <div className={`vsplitter${activeSplit === 'inspector' ? ' active' : ''}`} onMouseDown={startInspectorSplit} />
      )}
      {panel !== 'closed' && shownSelection && (
        <aside
          className={`workspace__inspector${panel === 'closing' ? ' closing' : ''}`}
          style={{ width: inspectorW }}
          onAnimationEnd={(e) => {
            if (e.animationName === 'inspector-out') setPanel('closed')
          }}
        >
          <div className="workspace__inspectorInner" style={{ width: inspectorW }}>
            <BandErrorBoundary name="inspector">
              <Inspector selection={shownSelection} />
            </BandErrorBoundary>
          </div>
        </aside>
      )}
    </div>
  )
}
