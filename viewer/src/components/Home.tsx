import { AlertTriangle, Clock, Trash2, Upload } from 'lucide-react'
import { useEffect, useRef } from 'react'

import type { SessionSummary } from '../api/client'
import { useStore } from '../store/store'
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

  useEffect(() => {
    void refreshSessions()
  }, [refreshSessions])

  const live = sessions.filter((s) => s.source === 'live' && s.live)
  const latestLive = live[0]
  const appSocket = `ws://${location.hostname}:${location.port === '5173' ? '9137' : location.port || '80'}/ws/app`
  const offline = serverStatus !== 'open'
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
      <div className="home__grid">
        <section className="home__left">
          <h2 className="sectionTitle">Start a session</h2>
          <div className="card">
            <div className="card__title">
              <span className={`dot ${latestLive ? 'on' : ''}`} />
              Connect to running app
            </div>
            <dl className="kv">
              <dt>socket</dt>
              <dd className="mono">{appSocket}</dd>
              <dt>app</dt>
              <dd className="mono">
                {latestLive
                  ? `${latestLive.app ?? '—'}${latestLive.environment ? ` · ${latestLive.environment}` : ''}`
                  : 'no app connected'}
              </dd>
              <dt>device</dt>
              <dd className="mono">{latestLive?.device ?? latestLive?.platform ?? '—'}</dd>
              <dt>viewer</dt>
              <dd className="mono">
                {health ? `chassis_devtools ${health.version}` : '—'}
                {health?.liveSessions ? ` · ${health.liveSessions} live` : ''}
              </dd>
            </dl>
            <div className="card__actions">
              <button className="btn primary" disabled={!latestLive} onClick={() => latestLive && void openSession(latestLive.id)}>
                {latestLive ? `Open ${latestLive.app ?? 'session'}` : 'Waiting for an app…'}
              </button>
              {model && (
                <button
                  className="btn"
                  onClick={() => navigate({ name: 'session', id: source && 'id' in source ? source.id : 'local' })}
                >
                  Back to session
                </button>
              )}
            </div>
            <p className="muted card__hint">
              In the app: <code>TelemetryRecorder(sinks: [LiveSink.localhost()])</code> passed to{' '}
              <code>Chassis.initialize</code>. Android emulator: <code>10.0.2.2</code>.
            </p>
          </div>

          <button className="dropzone" onClick={() => fileInput.current?.click()}>
            <Upload />
            <div className="dropzone__title">Open a trace file</div>
            <div className="mono muted">.chassis-trace · .json · .ndjson — drop here or browse</div>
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
            Launched with <code>dart run chassis_devtools:viewer</code>. The viewer never leaves your machine.{' '}
            <button className="link" onClick={() => void openSample()}>
              Open the sample trace
            </button>
            .
          </p>
        </section>

        <section className="home__right">
          <h2 className="sectionTitle home__sessionsTitle">
            Recent sessions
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
            <p className="muted home__policy">
              {health.persist === false
                ? `Recording to disk is off (--no-persist); earlier recordings are listed from ${health.recordings}.`
                : `Every live session is written to ${health.recordings} as it happens, so the trace of a bug you did not plan to record is still there${kept ? ` — ${kept} are kept` : ''}. Record in the viewer cuts a trace to save and share.`}
            </p>
          )}
          {sessionsError && <div className="banner error small">{sessionsError}</div>}
          {loading && <div className="muted">{loading}</div>}
          {sessions.length === 0 ? (
            <div className="card empty home__empty">
              <Clock />
              <h3>No sessions yet</h3>
              <p>Run your app with telemetry enabled and it will appear here the moment it starts dispatching.</p>
            </div>
          ) : (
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
                {sessions.map((s) => (
                  <SessionRow
                    key={s.id}
                    session={s}
                    onOpen={() => void openSession(s.id)}
                    onDelete={() => void deleteRecording(s.id)}
                  />
                ))}
              </tbody>
            </table>
          )}
        </section>
      </div>
    </div>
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
        <span className={`badge tiny ${isLive ? 'live' : 'file'}`}>{isLive ? 'LIVE' : session.source === 'live' ? 'ENDED' : 'FILE'}</span>
        <span className="mono" style={{ marginLeft: 10 }}>
          {session.app ?? session.fileName ?? session.id}
          {session.environment ? <span className="dim"> · {session.environment}</span> : null}
        </span>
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
