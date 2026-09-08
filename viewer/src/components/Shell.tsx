import { Activity, AlignLeft, Download, Layers, Map as MapIcon, PanelRight, Search, Square, Circle } from 'lucide-react'
import type { ReactNode } from 'react'

import { useStore } from '../store/store'
import { formatClock, formatCount } from '../trace/time'
import './shell.css'

export function Shell({ children }: { children: ReactNode }) {
  return (
    <div className="shell">
      <Rail />
      <div className="shell__main">
        <TopBar />
        <div className="shell__content">{children}</div>
      </div>
    </div>
  )
}

function Rail() {
  const route = useStore((s) => s.route)
  const bands = useStore((s) => s.bands)
  const toggleBand = useStore((s) => s.toggleBand)
  const navigate = useStore((s) => s.navigate)
  const hasModel = useStore((s) => s.model !== null)
  const inspectorOpen = useStore((s) => s.inspectorOpen)
  const setInspectorOpen = useStore((s) => s.setInspectorOpen)
  const inSession = route.name === 'session'
  return (
    <nav className="rail">
      <div className="rail__logo" title="chassis viewer">
        <svg viewBox="0 0 32 32" width="20" height="20">
          <circle cx="16" cy="16" r="11" fill="none" stroke="currentColor" strokeWidth="3" />
          <circle cx="16" cy="16" r="3.5" fill="currentColor" />
        </svg>
      </div>
      <RailButton
        icon={<Layers />}
        title="Sessions"
        active={route.name === 'home'}
        onClick={() => navigate({ name: 'home' })}
      />
      <RailButton
        icon={<MapIcon />}
        title="Map"
        active={inSession && !bands.map.collapsed}
        disabled={!hasModel}
        onClick={() => {
          if (!inSession) navigate({ name: 'session', id: 'local' })
          toggleBand('map')
        }}
      />
      <RailButton
        icon={<Activity />}
        title="Timeline"
        active={inSession && !bands.timeline.collapsed}
        disabled={!hasModel}
        onClick={() => toggleBand('timeline')}
      />
      <RailButton
        icon={<AlignLeft />}
        title="Events"
        active={inSession && !bands.events.collapsed}
        disabled={!hasModel}
        onClick={() => toggleBand('events')}
      />
      <span className="rail__gap" />
      <RailButton
        icon={<PanelRight />}
        title="Inspector (i)"
        active={inSession && inspectorOpen}
        disabled={!hasModel}
        onClick={() => setInspectorOpen(!inspectorOpen)}
      />
    </nav>
  )
}

function RailButton({
  icon,
  title,
  active,
  disabled,
  onClick,
}: {
  icon: ReactNode
  title: string
  active?: boolean
  disabled?: boolean
  onClick: () => void
}) {
  return (
    <button
      className={`rail__btn${active ? ' active' : ''}`}
      title={title}
      disabled={disabled}
      onClick={onClick}
      aria-label={title}
    >
      {icon}
    </button>
  )
}

function TopBar() {
  const model = useStore((s) => s.model)
  const version = useStore((s) => s.modelVersion)
  const source = useStore((s) => s.source)
  const appConnected = useStore((s) => s.appConnected)
  const recording = useStore((s) => s.recording)
  const serverStatus = useStore((s) => s.server.status)
  const health = useStore((s) => s.server.health)
  const route = useStore((s) => s.route)
  const bands = useStore((s) => s.bands)
  const toggleBand = useStore((s) => s.toggleBand)
  const inspectorOpen = useStore((s) => s.inspectorOpen)
  const setInspectorOpen = useStore((s) => s.setInspectorOpen)
  const stopRecording = useStore((s) => s.stopRecording)
  const resumeRecording = useStore((s) => s.resumeRecording)
  const saveTrace = useStore((s) => s.saveTrace)
  const search = useStore((s) => s.filters.search)
  const setFilters = useStore((s) => s.setFilters)
  const openSession = useStore((s) => s.openSession)
  const sessions = useStore((s) => s.sessions)
  void version

  const app = model?.session.app ?? '—'
  const env = model?.session.environment
  const isLive = source?.kind === 'live'
  const status: 'live' | 'recorded' | 'disconnected' | null = !model
    ? serverStatus === 'open'
      ? null
      : 'disconnected'
    : isLive
      ? appConnected
        ? 'live'
        : 'disconnected'
      : 'recorded'
  const liveCandidate = !model ? sessions.find((s) => s.live) : undefined

  return (
    <header className="topbar">
      <div className="topbar__app">
        {model ? (
          <>
            <span className="mono">{app}</span>
            {env && (
              <>
                <span className="topbar__dot">·</span>
                <span className="mono dim">{env}</span>
              </>
            )}
          </>
        ) : (
          <span className="dim">chassis viewer</span>
        )}
      </div>
      {status && (
        <span className={`badge ${status}`}>
          <span className="dot" />
          {status === 'live' ? 'LIVE' : status === 'recorded' ? 'RECORDED' : 'DISCONNECTED'}
        </span>
      )}
      {!model && liveCandidate && (
        <button className="btn small primary" onClick={() => void openSession(liveCandidate.id)}>
          <Circle /> Open live {liveCandidate.app ?? 'app'}
        </button>
      )}
      <span className="topbar__sep" />
      {model && isLive && appConnected ? (
        recording ? (
          <button className="btn danger" onClick={stopRecording} title="Stop following live events">
            <Square /> Stop
            <span className="mono" style={{ marginLeft: 4 }}>
              {formatClock(model.endT).slice(0, 8)} · {formatCount(model.events.length)}
            </span>
          </button>
        ) : (
          <button className="btn" onClick={resumeRecording} title="Resume following live events">
            <Circle className="k-error" /> Record
            <span className="mono dim">paused</span>
          </button>
        )
      ) : (
        <button className="btn ghost" disabled title="No live app connected">
          <Circle /> Record <span className="mono dim">no live app</span>
        </button>
      )}
      <button className="btn" disabled={!model} onClick={saveTrace} title="Download the session as a trace file">
        <Download /> Save trace <span className="kbd">⌘S</span>
      </button>
      {route.name === 'session' && model && (
        <>
          <span className="topbar__sep" />
          <span className="sectionTitle" style={{ marginRight: 2 }}>
            Sections
          </span>
          <div className="segmented">
            <button className={bands.map.collapsed ? '' : 'on'} onClick={() => toggleBand('map')}>
              <MapIcon /> Map
            </button>
            <button className={bands.timeline.collapsed ? '' : 'on'} onClick={() => toggleBand('timeline')}>
              <Activity /> Timeline
            </button>
            <button className={bands.events.collapsed ? '' : 'on'} onClick={() => toggleBand('events')}>
              <AlignLeft /> Events
            </button>
            <button className={inspectorOpen ? 'on' : ''} onClick={() => setInspectorOpen(!inspectorOpen)} title="Inspector (i)">
              <PanelRight /> Inspector
            </button>
          </div>
        </>
      )}
      <div className="topbar__spacer" />
      <label className="search">
        <Search />
        <input
          id="global-search"
          placeholder="Search classes, messages, ids…"
          value={search}
          onChange={(e) => setFilters({ search: e.target.value })}
          spellCheck={false}
        />
        <span className="kbd">⌘K</span>
      </label>
      <span className="mono dim topbar__count">
        {model ? `${formatCount(model.events.length)} events` : health ? `v${health.version}` : ''}
      </span>
    </header>
  )
}
