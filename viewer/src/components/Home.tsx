import { AlertTriangle, ArrowRight, Clock, Monitor, Radio, Smartphone, Trash2, Upload } from 'lucide-react'
import { useEffect, useRef } from 'react'

import type { SessionSummary } from '../api/client'
import { useStore } from '../store/store'
import { DEMO } from '../config'
import { OverlayScrollbar } from './scroll/OverlayScrollbar'
import { formatClock, formatCount, formatRecordedAt } from '../trace/time'
import './home.css'

export function Home() {
  const sessions = useStore((s) => s.sessions)
  const sessionsError = useStore((s) => s.sessionsError)
  const serverStatus = useStore((s) => s.server.status)
  const health = useStore((s) => s.server.health)
  const openSession = useStore((s) => s.openSession)
  const openSample = useStore((s) => s.openSample)
  const openLocalText = useStore((s) => s.openLocalText)
  const refreshSessions = useStore((s) => s.refreshSessions)
  const loading = useStore((s) => s.loading)
  const error = useStore((s) => s.error)
  const model = useStore((s) => s.model)
  const source = useStore((s) => s.source)
  const navigate = useStore((s) => s.navigate)
  const deleteRecording = useStore((s) => s.deleteRecording)
  const fileInput = useRef<HTMLInputElement>(null)
  const scroller = useRef<HTMLDivElement>(null)
  const tableScroller = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (DEMO) return
    void refreshSessions()
    const timer = window.setInterval(() => void refreshSessions(), 5000)
    return () => window.clearInterval(timer)
  }, [refreshSessions])

  const live = sessions.filter((s) => s.source === 'live' && s.live)
  const appPort = import.meta.env.DEV ? import.meta.env.VITE_CHASSIS_DEVTOOLS_PORT ?? '9137' : location.port || (location.protocol === 'https:' ? '443' : '80')
  const appSocket = `${location.protocol === 'https:' ? 'wss' : 'ws'}://${location.hostname}:${appPort}/ws/app`
  const offline = !DEMO && serverStatus !== 'open'
  const recordings = sessions.filter((s) => !(s.source === 'live' && s.live))
  const policy = health?.retention
  const kept = policy
    ? [
        policy.maxRecordings > 0 ? `the newest ${policy.maxRecordings}` : null,
        policy.maxBytes > 0 ? `up to ${Math.round(policy.maxBytes / 1048576)} MB` : null,
        `${policy.days} days`,
      ]
        .filter(Boolean)
        .join(', ')
    : null

  return (
    <div className="home" ref={scroller}>
      <OverlayScrollbar scroller={scroller} />
      {offline && (
        <div className="banner error">
          <AlertTriangle />
          <span>
            Lost connection to the viewer server — reconnecting. Run <code>dart run chassis_devtools:viewer</code> if
            it is not started.
          </span>
        </div>
      )}
      {error && (
        <div className="banner error">
          <AlertTriangle />
          <span>{error}</span>
        </div>
      )}
      <header className="home__heading">
        <div>
          <h1>{DEMO ? 'Explore Chassis DevTools' : 'Sessions'}</h1>
          <p className="muted">{DEMO ? 'Inspect a sample session or open your own trace.' : 'Choose a running app or revisit a recording.'}</p>
        </div>
        {model && (
          <button
            className="btn"
            onClick={() => navigate({ name: 'session', id: source && 'id' in source ? source.id : 'local' })}
          >
            Back to session <ArrowRight />
          </button>
        )}
      </header>
      {sessionsError && <div className="banner error small">{sessionsError}</div>}
      {loading && <p className="muted">{loading}</p>}
      {!DEMO && <section className="home__live" aria-labelledby="live-sessions-title">
        <h2 className="sectionTitle" id="live-sessions-title">
          Live sessions <span className="home__count">{live.length}</span>
        </h2>
        {live.length > 0 ? (
          <div className="home__liveGrid">
            {live.map((session) => (
              <LiveSessionCard key={session.id} session={session} onOpen={() => void openSession(session.id)} />
            ))}
          </div>
        ) : (
          <div className="card home__waiting">
            <Radio />
            <div>
              <h3>Waiting for an app</h3>
              <p className="muted">Start an app with telemetry enabled. Each connected session will appear here.</p>
            </div>
          </div>
        )}
      </section>}
      <div className="home__grid">
        <section className="home__left">
          <h2 className="sectionTitle">Open a trace</h2>
          <button className="dropzone" onClick={() => fileInput.current?.click()}>
            <Upload />
            <div className="dropzone__title">Open a trace file</div>
            <div className="muted">Drop a trace here or click to browse</div>
            <div className="mono muted">.chassis-trace · .json · .ndjson</div>
            <input
              ref={fileInput}
              type="file"
              accept=".json,.ndjson,application/json"
              multiple
              hidden
              onChange={(e) => {
                for (const file of e.target.files ?? []) {
                  void file.text().then((text) => openLocalText(file.name, text))
                }
                e.target.value = ''
              }}
            />
          </button>

          <p className="muted home__foot">
            Trace files stay in your browser.{' '}
            <button className="link" onClick={() => void openSample()}>Open the sample trace</button>.
          </p>
          {!DEMO && <details className="card home__connect" open={live.length === 0}>
            <summary>Connect an app</summary>
            <p className="muted card__hint">
              Pass <code>TelemetryRecorder(sinks: [LiveSink.localhost()])</code> to <code>Chassis.initialize</code>.
            </p>
            <dl className="kv">
              <dt>Socket</dt>
              <dd className="mono" title={appSocket}>{appSocket}</dd>
              <dt>Viewer</dt>
              <dd>{health ? `chassis_devtools ${health.version}` : '—'}</dd>
            </dl>
            <p className="muted card__hint">
              Android emulator: <code>10.0.2.2</code>. Start the server with <code>dart run chassis_devtools:viewer</code>.
            </p>
          </details>}
        </section>

        {DEMO ? (
          <section className="card home__right">
            <h2 className="sectionTitle">Follow a session from dispatch to state</h2>
            <p className="muted">Explore the architecture, inspect policy decisions, and step through events on the timeline.</p>
            <button className="btn primary" onClick={() => void openSample()}>Explore the sample</button>
          </section>
        ) : <section className="home__right">
          <h2 className="sectionTitle home__sessionsTitle">
            Recordings
            {recordings.length > 0 && (
              <button
                className="link home__clear"
                onClick={() => void deleteRecording('all')}
                title="Delete every recording — the live sessions stay"
              >
                <Trash2 /> Clear recordings
              </button>
            )}
          </h2>
          {/* What the server keeps and why: the flight recorder behind the viewer's Record. */}
          {health?.recordings && (
            <details className="muted home__policy">
              <summary>Automatic recordings{health.persist === false ? ' · off' : kept ? ` · ${kept}` : ''}</summary>
              <p>
                {health.persist === false
                  ? `Recording to disk is off (--no-persist); earlier recordings are listed from ${health.recordings}.`
                  : `Every live session is written to ${health.recordings} as it happens, so the trace of a bug you did not plan to record is still there${kept ? ` — ${kept} are kept` : ''}. Record in the viewer cuts a trace to save and share.`}
              </p>
            </details>
          )}
          {recordings.length === 0 ? (
            <div className="card empty home__empty">
              <Clock />
              <h3>No recordings yet</h3>
              <p>Ended sessions and saved traces appear here. Your running apps stay in Live sessions above.</p>
            </div>
          ) : (
            <div className="sessions__table" ref={tableScroller}>
              <OverlayScrollbar scroller={tableScroller} />
              <table className="table sessions">
                <thead>
                  <tr>
                    <th>App</th>
                    <th>Device</th>
                    <th>Duration</th>
                    <th>Events</th>
                    <th>Recorded</th>
                    <th />
                  </tr>
                </thead>
                <tbody>
                  {recordings.map((s) => (
                    <SessionRow
                      key={s.id}
                      session={s}
                      onOpen={() => void openSession(s.id)}
                      onDelete={() => void deleteRecording(s.id)}
                    />
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>}
      </div>
    </div>
  )
}

function LiveSessionCard({ session, onOpen }: { session: SessionSummary; onOpen: () => void }) {
  const DeviceIcon = /android|ios/i.test(session.platform ?? '') ? Smartphone : Monitor
  const app = session.app ?? 'Unnamed app'
  const device = session.device ?? session.platform ?? 'Unknown device'
  return (
    <button className="card liveSession" onClick={onOpen} aria-label={`Open ${app} · ${device} · ${session.id}`}>
      <span className="liveSession__top">
        <span className="badge tiny live"><span className="liveSession__dot" />LIVE</span>
        {session.environment && <span className="liveSession__environment">{session.environment}</span>}
        <ArrowRight className="liveSession__arrow" />
      </span>
      <span className="liveSession__name">{app}</span>
      <span className="liveSession__device"><DeviceIcon />{device}</span>
      <span className="liveSession__stats">
        <span><b className="mono">{formatClock(session.durationUs).slice(0, 8)}</b> recorded</span>
        <span><b className="mono">{formatCount(session.eventCount)}</b> {session.eventCount === 1 ? 'event' : 'events'}</span>
      </span>
      <span className="liveSession__footer">
        <span>Started {formatRecordedAt(session.startedAt)}</span>
        <span className="mono" title={session.id}>{session.id}</span>
      </span>
    </button>
  )
}

function SessionRow({
  session,
  onOpen,
  onDelete,
}: {
  session: SessionSummary
  onOpen: () => void
  onDelete: () => void
}) {
  const isLive = session.source === 'live' && session.live
  return (
    <tr onClick={onOpen} className="clickable">
      <td>
        <div className="sessions__app">
          <span className={`badge tiny ${isLive ? 'live' : 'file'}`}>{isLive ? 'LIVE' : session.source === 'live' ? 'ENDED' : 'FILE'}</span>
          <span className="sessions__identity">
            <span className="sessions__name">{session.app ?? session.fileName ?? session.id}</span>
            {session.environment && <span className="sessions__environment">{session.environment}</span>}
          </span>
        </div>
      </td>
      <td>{session.device ?? session.platform ?? '—'}</td>
      <td className="mono">{formatClock(session.durationUs).slice(0, 8)}</td>
      <td className="mono">{formatCount(session.eventCount)}</td>
      <td>{isLive ? 'now — in memory' : formatRecordedAt(session.startedAt)}</td>
      <td className="sessions__actions">
        {!isLive && (
          <button
            className="iconBtn"
            title="Delete this recording"
            onClick={(e) => {
              e.stopPropagation()
              onDelete()
            }}
          >
            <Trash2 />
          </button>
        )}
      </td>
    </tr>
  )
}
