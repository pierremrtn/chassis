import { Bug, Circle, Download, Eraser, Network, Square } from 'lucide-react'
import type { ReactNode } from 'react'

import { useStore } from '../store/store'
import { formatClock, formatCount } from '../trace/time'
import './shell.css'

export function Shell({ children }: { children: ReactNode }) {
  return (
    <div className="shell">
      <div className="shell__main">
        <TopBar />
        <div className="shell__content">{children}</div>
      </div>
    </div>
  )
}

function TopBar() {
  const model = useStore((s) => s.model)
  const version = useStore((s) => s.modelVersion)
  const source = useStore((s) => s.source)
  const appConnected = useStore((s) => s.appConnected)
  const recorder = useStore((s) => s.recorder)
  const serverStatus = useStore((s) => s.server.status)
  const health = useStore((s) => s.server.health)
  const route = useStore((s) => s.route)
  const mode = useStore((s) => s.mode)
  const setMode = useStore((s) => s.setMode)
  const startRecording = useStore((s) => s.startRecording)
  const stopRecording = useStore((s) => s.stopRecording)
  const clearTrace = useStore((s) => s.clearTrace)
  const saveTrace = useStore((s) => s.saveTrace)
  const openSession = useStore((s) => s.openSession)
  const navigate = useStore((s) => s.navigate)
  const sessions = useStore((s) => s.sessions)
  void version

  const app = model?.session.app ?? '—'
  const env = model?.session.environment
  const isLive = source?.kind === 'live'
  const inSession = route.name === 'session' && model !== null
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
  const count = model?.events.length ?? 0
  const length = model ? `${formatClock(model.endT).slice(0, 8)} · ${formatCount(count)}` : ''

  return (
    <header className="topbar">
      {/* The app being watched — or the viewer itself. Click: back to the sessions. */}
      <button className="topbar__app" onClick={() => navigate({ name: 'home' })} title="All sessions">
        <span className="topbar__logo">
          <svg viewBox="0 0 32 32">
            <circle cx="16" cy="16" r="11" fill="none" stroke="currentColor" strokeWidth="3" />
            <circle cx="16" cy="16" r="3.5" fill="currentColor" />
          </svg>
        </span>
        {inSession ? (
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
      </button>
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
      {inSession && (
        <>
          <span className="topbar__sep" />
          <div className="segmented" title="Overview: the project's architecture. Debug: the session in time.">
            <button className={mode === 'overview' ? 'on' : ''} onClick={() => setMode('overview')}>
              <Network /> Overview
            </button>
            <button className={mode === 'debug' ? 'on' : ''} onClick={() => setMode('debug')}>
              <Bug /> Debug
            </button>
          </div>
        </>
      )}
      {/*
        The recorder, live only — a file is already a trace. Events flow into
        the view as they come; Record starts a trace at that moment, Stop
        completes it, then it can be saved. Clear empties the view.
      */}
      {inSession && isLive && (
        <>
          <span className="topbar__sep" />
          {recorder === 'recording' ? (
            <button className="btn danger" onClick={stopRecording} title="Stop the recording — what comes after is left out">
              <span className="topbar__rec" /> Stop
              <span className="mono" style={{ marginLeft: 4 }}>
                {length}
              </span>
            </button>
          ) : (
            <button
              className="btn"
              onClick={startRecording}
              disabled={!appConnected}
              title={appConnected ? 'Start a trace here — the view restarts on the next event' : 'The app is disconnected'}
            >
              <Circle className="k-error" /> Record
            </button>
          )}
          {recorder === 'stopped' && (
            <>
              <span className="mono dim" title="Length of the recording · events">
                <Square className="topbar__stopped" /> {length}
              </span>
              <button className="btn primary" onClick={saveTrace} title="Download the recording as a trace file">
                <Download /> Save trace <span className="kbd">⌘S</span>
              </button>
            </>
          )}
          {recorder !== 'recording' && (
            <button className="btn ghost" onClick={clearTrace} disabled={count === 0} title="Empty the view; live events flow in again">
              <Eraser /> Clear
            </button>
          )}
        </>
      )}
      <div className="topbar__spacer" />
      <span className="mono dim topbar__count">{!model && health ? `v${health.version}` : ''}</span>
    </header>
  )
}
