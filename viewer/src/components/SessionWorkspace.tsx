import { AlertTriangle } from 'lucide-react'
import { useCallback, useRef, useState } from 'react'

import { useStore } from '../store/store'
import { EventsBand } from './events/EventsBand'
import { Inspector } from './inspector/Inspector'
import { MapBand } from './map/MapBand'
import { TimelineBand } from './timeline/TimelineBand'
import './workspace.css'

type BandKey = 'map' | 'timeline' | 'events'
const ORDER: BandKey[] = ['map', 'timeline', 'events']

export function SessionWorkspace() {
  const model = useStore((s) => s.model)
  const loading = useStore((s) => s.loading)
  const error = useStore((s) => s.error)
  const bands = useStore((s) => s.bands)
  const setBandWeight = useStore((s) => s.setBandWeight)
  const inspectorOpen = useStore((s) => s.inspectorOpen)
  const source = useStore((s) => s.source)
  const appConnected = useStore((s) => s.appConnected)
  const serverStatus = useStore((s) => s.server.status)
  const closeSession = useStore((s) => s.closeSession)
  const columnRef = useRef<HTMLDivElement>(null)
  const [inspectorW, setInspectorW] = useState(400)
  const [activeSplit, setActiveSplit] = useState<string | null>(null)

  const startSplit = useCallback(
    (above: BandKey, below: BandKey) => (e: React.MouseEvent) => {
      e.preventDefault()
      const column = columnRef.current
      if (!column) return
      const state = useStore.getState().bands
      const expanded = ORDER.filter((k) => !state[k].collapsed)
      const totalWeight = expanded.reduce((sum, k) => sum + state[k].weight, 0)
      const usable = column.clientHeight - 34 * (ORDER.length - expanded.length) - 5 * (ORDER.length - 1)
      const pxPerWeight = usable / totalWeight
      const startY = e.clientY
      const wAbove = state[above].weight
      const wBelow = state[below].weight
      setActiveSplit(`${above}-${below}`)
      const onMove = (ev: MouseEvent) => {
        const dw = (ev.clientY - startY) / pxPerWeight
        const min = 80 / pxPerWeight
        const a = Math.max(min, Math.min(wAbove + wBelow - min, wAbove + dw))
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

  // Splitters sit between consecutive expanded bands.
  const expanded = ORDER.filter((k) => !bands[k].collapsed)
  const splitterAfter = (k: BandKey): BandKey | null => {
    const i = expanded.indexOf(k)
    return i === -1 || i === expanded.length - 1 ? null : expanded[i + 1]!
  }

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
        <MapBand />
        {splitterAfter('map') && (
          <div
            className={`splitter${activeSplit === `map-${splitterAfter('map')}` ? ' active' : ''}`}
            onMouseDown={startSplit('map', splitterAfter('map')!)}
          />
        )}
        <TimelineBand />
        {splitterAfter('timeline') && (
          <div
            className={`splitter${activeSplit === 'timeline-events' ? ' active' : ''}`}
            onMouseDown={startSplit('timeline', 'events')}
          />
        )}
        <EventsBand />
      </div>
      {inspectorOpen && (
        <>
          <div className={`vsplitter${activeSplit === 'inspector' ? ' active' : ''}`} onMouseDown={startInspectorSplit} />
          <aside className="workspace__inspector" style={{ width: inspectorW }}>
            <Inspector />
          </aside>
        </>
      )}
    </div>
  )
}
