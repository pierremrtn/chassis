import { ArrowLeft, ArrowRight, Copy, Crosshair, Filter, X } from 'lucide-react'
import { useMemo, useRef } from 'react'

import { chainLabel, describeEvent, payloadOf } from '../../model/describe'
import { diffValues, changedFields } from '../../model/diff'
import { buildGraph, msgNodeId, staticMapFor, vmNodeId, type Graph } from '../../model/graph'
import { previousState, stateAt, type Flow, type SessionModel, type Track } from '../../model/session'
import { useStore, type Selection } from '../../store/store'
import { formatClock, formatDuration } from '../../trace/time'
import { expandReprs } from '../../trace/repr'
import type { TraceEvent, Value } from '../../trace/types.gen'
import { toJsonText } from '../../trace/value'
import { OverlayScrollbar } from '../scroll/OverlayScrollbar'
import { ValueTree } from './ValueTree'
import './inspector.css'

/** The panel for one selection — the workspace passes the last one while the panel slides shut. */
export function Inspector({ selection }: { selection: Selection }) {
  const model = useStore((s) => s.model)!
  const version = useStore((s) => s.modelVersion)
  const select = useStore((s) => s.select)
  const canBack = useStore((s) => s.historyAt > 0)
  const canForward = useStore((s) => s.historyAt < s.history.length - 1)
  const historyBack = useStore((s) => s.historyBack)
  const historyForward = useStore((s) => s.historyForward)
  const staticMap = useStore((s) => s.staticMap)
  const graph = useMemo(() => buildGraph(model, staticMapFor(model, staticMap)), [model, version, staticMap])
  const bodyRef = useRef<HTMLDivElement>(null)

  let body: React.ReactNode
  if (selection.type === 'event') {
    const event = model.events.find((e) => e.seq === selection.seq)
    body = event ? <EventInspector model={model} event={event} graph={graph} /> : <Missing />
  } else if (selection.type === 'flow') {
    const flow = model.flows.get(selection.id)
    body = flow ? <EventInspector model={model} event={keyEventOf(flow)} graph={graph} /> : <Missing />
  } else if (selection.type === 'vm') {
    const track = model.tracks.get(selection.key)
    body = track ? <VmInspector model={model} track={track} graph={graph} /> : <Missing />
  } else {
    body = <NodeInspector model={model} graph={graph} id={selection.id} />
  }

  return (
    <div className="inspector">
      <header className="inspector__header">
        <span className="inspector__nav">
          <button className="btn ghost small" disabled={!canBack} onClick={historyBack} title="Back to the previous selection" aria-label="Back">
            <ArrowLeft />
          </button>
          <button className="btn ghost small" disabled={!canForward} onClick={historyForward} title="Forward" aria-label="Forward">
            <ArrowRight />
          </button>
        </span>
        <span className="band__spacer" />
        <button className="btn ghost small" onClick={() => select(null)} title="Close (esc)" aria-label="Close">
          <X />
        </button>
      </header>
      <div className="inspector__body" ref={bodyRef}>
        <OverlayScrollbar scroller={bodyRef} />
        {body}
      </div>
    </div>
  )
}

function Missing() {
  return <div className="empty">The selected item is no longer in the session.</div>
}

function keyEventOf(flow: Flow): TraceEvent {
  return flow.events.find((e) => e.kind === 'resultReceived') ?? flow.events[flow.events.length - 1]!
}

// ── Event ───────────────────────────────────────────────────────────────

function EventInspector({ model, event, graph }: { model: SessionModel; event: TraceEvent; graph: Graph }) {
  const select = useStore((s) => s.select)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const focusMapNode = useStore((s) => s.focusMapNode)
  const showToast = useStore((s) => s.showToast)
  const d = describeEvent(model, event)
  const flow = d.flow
  const payload = payloadOf(event)
  const prev = event.kind === 'stateChanged' ? previousState(model, event) : undefined
  const prevValue = prev ? expandReprs(prev.value) : undefined
  const nextValue = event.kind === 'stateChanged' ? expandReprs(event.next) : undefined
  const diff = prev ? diffValues(prevValue, nextValue) : undefined
  const changed = diff ? changedFields(diff) : []
  const headline = `${event.kind}${d.flowId !== null ? ` #${d.flowId}` : ''}`
  const metaChips: string[] = []
  if (event.kind === 'resultReceived') {
    metaChips.push(`invalidation ${event.invalidation}`)
    if (event.wasOptimistic) metaChips.push('optimistic')
    if (flow?.durationUs !== undefined) metaChips.push(formatDuration(flow.durationUs))
  } else if (event.kind === 'dispatchRequested') {
    metaChips.push(event.messageKind, `policy ${event.policy.type}${event.policy.debounceMs ? ` ${event.policy.debounceMs} ms` : ''}`)
    if (event.optimistic) metaChips.push('optimistic')
  } else if (event.kind === 'policyOutcome') {
    metaChips.push(event.decision)
    if (event.winnerDispatchId !== undefined) metaChips.push(`winner #${event.winnerDispatchId}`)
  } else if (event.kind === 'watchEnded') {
    metaChips.push(`reason ${event.reason}`)
    if (flow?.durationUs !== undefined) metaChips.push(`lived ${formatDuration(flow.durationUs)}`)
  } else if (event.kind === 'watchStarted') {
    if (event.replacedPrevious) metaChips.push('replaced previous')
  } else if (event.kind === 'eventSent') {
    if (event.buffered) metaChips.push('buffered')
  } else if (event.kind === 'stateChanged') {
    metaChips.push(`${changed.length} ${changed.length === 1 ? 'field' : 'fields'} changed`)
  } else if (event.kind === 'uncaughtError') {
    metaChips.push(event.source, event.fatal ? 'fatal' : 'non-fatal')
    if (event.library) metaChips.push(event.library)
    if (event.coalesced > 0) metaChips.push(`+${event.coalesced} identical`)
  }
  const mapTarget =
    flow ? msgNodeId(flow.messageType) : 'vm' in event && event.vm ? vmNodeId(event.vm.type) : null

  return (
    <>
      <div className="inspector__section">
        <div className={`sectionTitle ${d.isError ? 'k-error' : ''}`}>
          <span className={`dotc ${d.isError ? 'k-error' : d.kindClass}`} /> Event{d.isError ? ' · error' : ''}
        </div>
        <h2 className="mono inspector__title">{headline}</h2>
        <div className="mono muted inspector__meta">
          <span>{formatClock(event.t)}</span>
          {metaChips.map((c) => (
            <span key={c} className={c.startsWith('invalidation none') ? 'k-success' : c === 'fatal' ? 'k-error' : ''}>
              {c}
            </span>
          ))}
        </div>
        {d.owner && (
          <div className="mono muted">
            <span className="k-vm">{d.owner}</span>
            {flow?.handler && event.kind !== 'stateChanged' ? (
              <>
                {' '}
                · <span className="k-handler">{flow.handler}</span>
              </>
            ) : null}
          </div>
        )}
        {event.kind === 'uncaughtError' && event.context && <div className="mono muted">{event.context}</div>}
      </div>

      {flow && (
        <div className="inspector__section">
          <div className="sectionTitle">Causal chain</div>
          <Chain model={model} flow={flow} current={event} />
        </div>
      )}

      {event.kind === 'stateChanged' && diff && prev ? (
        <div className="inspector__section">
          <div className="sectionTitle">
            State diff <span className="mono dim">{changed.length ? changed.join(', ') : 'no change'}</span>
          </div>
          <div className="diffCols">
            <div>
              <div className="diffCols__title k-error">before · {formatClock(prev.t)}</div>
              <ValueTree value={prevValue} label={event.stateType} diff={diff} side="before" />
            </div>
            <div>
              <div className="diffCols__title k-success">after</div>
              <ValueTree value={nextValue} label={event.stateType} diff={diff} side="after" />
            </div>
          </div>
        </div>
      ) : (
        payload && (
          <div className="inspector__section">
            <div className="sectionTitle">
              Payload <span className="mono k-success">{payload.label}</span>
            </div>
            <ValueTree value={payload.value as Value} expandDepth={3} />
          </div>
        )
      )}

      <div className="inspector__actions">
        {mapTarget && graph.nodes.has(mapTarget) && (
          <button className="btn primary" onClick={() => focusMapNode(mapTarget)}>
            <Crosshair /> Reveal on map
          </button>
        )}
        {payload && (
          <button
            className="btn"
            onClick={() => {
              void navigator.clipboard.writeText(toJsonText(payload.value as Value)).then(() => showToast('Payload copied'))
            }}
          >
            <Copy /> Copy payload
          </button>
        )}
        {flow && flow.kind !== 'watch' && flow.winnerDispatchId !== undefined && (
          <button
            className="btn"
            onClick={() => {
              const winner = model.flows.get(flow.winnerDispatchId!)
              if (winner) {
                select({ type: 'flow', id: winner.id })
                setPlayhead(winner.requestedAt)
              }
            }}
          >
            Go to winner #{flow.winnerDispatchId}
          </button>
        )}
      </div>
    </>
  )
}

function Chain({ model, flow, current }: { model: SessionModel; flow: Flow; current: TraceEvent }) {
  const select = useStore((s) => s.select)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const events = flow.events
  const t0 = events[0]?.t ?? 0
  const last = events[events.length - 1]
  const total = last ? last.t - t0 : 0
  return (
    <ol className="chain">
      {events.map((e, i) => {
        const { subject, detail } = chainLabel(model, e)
        const isCurrent = e.seq === current.seq
        const d = describeEvent(model, e)
        const colorClass = e.kind === 'policyOutcome' ? 'k-policy' : d.isError ? 'k-error' : e.kind === 'resultReceived' ? 'k-success' : e.kind === 'watchEmission' ? 'k-watch' : d.kindClass
        return (
          <li key={e.seq} className={`chain__item${isCurrent ? ' current' : ''}`}>
            <button
              className="chain__row"
              onClick={() => {
                select({ type: 'event', seq: e.seq })
                setPlayhead(e.t)
              }}
            >
              <span className={`chain__dot ${colorClass}`} />
              <span className="chain__text">
                <span className={`mono chain__subject ${colorClass}`}>{subject}</span>
                <span className="mono muted chain__detail">
                  <span className={colorClass}>{e.kind}</span>
                  {' · '}
                  {formatClock(e.t).slice(3)}
                  {i > 0 ? ` · +${formatDuration(e.t - events[i - 1]!.t)}` : ''}
                  {detail ? ` · ${detail}` : ''}
                </span>
              </span>
            </button>
          </li>
        )
      })}
      <li className="chain__total mono muted">
        total {formatDuration(total)}
        {flow.status === 'inflight' || flow.status === 'active' ? ' · still running' : ''}
      </li>
    </ol>
  )
}

// ── ViewModel state ─────────────────────────────────────────────────────

/** An instance's state at time `t`, shown as a payload; `instance` links to the instance. */
function StateSection({ track, t, instance }: { track: Track; t: number; instance?: boolean }) {
  const select = useStore((s) => s.select)
  const showToast = useStore((s) => s.showToast)
  // Before the instance's first state (a recording opens at t = 0), its
  // initial state stands in — the instance was chosen, it has a state.
  const snap = stateAt(track, t) ?? track.states[0]
  if (!snap) return <div className="inspector__section muted">No state recorded for this instance.</div>
  const latest = snap === track.states[track.states.length - 1]
  const when = snap.t > t ? `initial · ${formatClock(snap.t)}` : latest ? 'latest' : `at ${formatClock(snap.t)}`
  return (
    <div className="inspector__section">
      <div className="sectionTitle">
        State <span className="mono k-success">{snap.stateType}</span>
        <span className="band__spacer" />
        {instance && (
          <button className="mono inspector__link" onClick={() => select({ type: 'vm', key: track.key })} title="Open this instance">
            #{track.vm.id}
          </button>
        )}
        <span className="mono muted inspector__when">{when}</span>
        <button
          className="btn ghost small"
          title="Copy the state as JSON"
          aria-label="Copy state"
          onClick={() => {
            void navigator.clipboard.writeText(toJsonText(snap.value)).then(() => showToast('State copied'))
          }}
        >
          <Copy />
        </button>
      </div>
      <ValueTree value={snap.value} label={snap.stateType} expandDepth={3} />
    </div>
  )
}

/**
 * The instance to show for a ViewModel type at time `t`: one alive then, else
 * the last one created by then, else the first one (before anything existed).
 */
function instanceAt(instances: Track[], t: number): Track | undefined {
  const bornBy = instances.filter((tr) => (tr.createdAt ?? 0) <= t)
  const alive = bornBy.filter((tr) => tr.disposedAt === undefined || tr.disposedAt > t)
  return alive[alive.length - 1] ?? bornBy[bornBy.length - 1] ?? instances[0]
}

// ── ViewModel instance ──────────────────────────────────────────────────

function VmInspector({ model, track, graph }: { model: SessionModel; track: Track; graph: Graph }) {
  const focusMapNode = useStore((s) => s.focusMapNode)
  const playhead = useStore((s) => s.playhead)
  const node = graph.nodes.get(vmNodeId(track.vm.type))
  const messages = new Map<string, { count: number; kind: Flow['kind']; errors: number }>()
  for (const f of track.flows) {
    const m = messages.get(f.messageType) ?? { count: 0, kind: f.kind, errors: 0 }
    m.count++
    if (f.error) m.errors++
    messages.set(f.messageType, m)
  }
  return (
    <>
      <div className="inspector__section">
        <div className="sectionTitle">
          <span className="dotc k-vm" /> ViewModel
        </div>
        <h2 className="mono inspector__title">
          {track.vm.type} <span className="muted">#{track.vm.id}</span>
        </h2>
        <div className="mono muted">
          {node?.source?.file ?? (track.createdAt !== undefined ? `created ${formatClock(track.createdAt)}` : 'created before the recording')}
          {track.disposedAt !== undefined ? ` · disposed ${formatClock(track.disposedAt)}` : ' · alive'}
        </div>
      </div>
      <StateSection track={track} t={playhead ?? model.endT} />
      <div className="inspector__section">
        <div className="sectionTitle">Dispatched messages · {messages.size}</div>
        <ul className="msgList">
          {[...messages.entries()].map(([type, m]) => (
            <li key={type} className="msgList__item">
              <span className={`swatch k-${m.kind === 'command' ? 'command' : m.kind}`} />
              <span className="mono">{type}</span>
              <span className="mono muted">
                ×{m.count}
                {m.errors ? <span className="k-error"> · {m.errors} err</span> : null}
              </span>
            </li>
          ))}
        </ul>
      </div>
      {node && (
        <div className="inspector__actions">
          <button className="btn primary" onClick={() => focusMapNode(node.id)}>
            <Crosshair /> Show on map
          </button>
        </div>
      )}
    </>
  )
}

// ── Map node ─────────────────────────────────────────────────────────────

/** Provenance in the legend's words; a dependency has nothing to observe. */
function provenanceLabel(e: { kind: string; provenance: string }): string {
  if (e.kind === 'dependsOn' || e.kind === 'implementedBy') return ''
  return e.provenance === 'confirmed' ? 'observed' : e.provenance === 'inferred' ? 'not observed' : 'not declared'
}

function NodeInspector({ model, graph, id }: { model: SessionModel; graph: Graph; id: string }) {
  const setFilters = useStore((s) => s.setFilters)
  const subject = useStore((s) => s.filters.subject)
  const select = useStore((s) => s.select)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const playhead = useStore((s) => s.playhead)
  // The overview reads the architecture: declaration and wiring, nothing
  // from the session's timeline.
  const overview = useStore((s) => s.mode === 'overview')
  const node = graph.nodes.get(id)
  if (!node) return <Missing />
  const out = [...graph.edges.values()].filter((e) => e.from === id)
  const inn = [...graph.edges.values()].filter((e) => e.to === id)
  const kindLabel: Record<string, string> = {
    viewModel: 'ViewModel',
    command: 'Command',
    readQuery: 'ReadQuery',
    watchQuery: 'WatchQuery',
    handler: 'Handler',
    port: 'Repository port',
    implementation: 'Implementation',
  }
  // What the edges mean, seen from this node.
  const inTitle: Record<string, string> = {
    command: 'Dispatched by',
    readQuery: 'Dispatched by',
    watchQuery: 'Watched by',
    handler: 'Handles',
    port: 'Used by',
    implementation: 'Used by',
  }
  const outTitle: Record<string, string> = {
    viewModel: 'Messages',
    command: 'Handler',
    readQuery: 'Handler',
    watchQuery: 'Handler',
    handler: 'Dependencies',
    port: 'Implementations',
  }
  const flows = [...model.flows.values()]
    .filter((f) => (node.kind === 'viewModel' ? f.vm.type === node.name : node.kind === 'handler' ? f.handler === node.name : f.messageType === node.name))
    .slice(-8)
    .reverse()
  // A ViewModel type is a set of instances: the one alive at the playhead
  // stands for it — its state, with a link to the instance when there are
  // several. The flow list is for the other kinds.
  const instances = node.kind === 'viewModel' ? [...model.tracks.values()].filter((t) => t.vm.type === node.name) : []
  const t = playhead ?? model.endT
  const instance = node.kind === 'viewModel' ? instanceAt(instances, t) : undefined
  return (
    <>
      <div className="inspector__section">
        <div className="sectionTitle">
          <span className={`dotc k-${node.kind}`} /> {kindLabel[node.kind] ?? node.kind}
        </div>
        <h2 className="mono inspector__title">{node.name}</h2>
        <div className="mono muted">
          {node.source?.file ? `${node.source.file}${node.source.line ? `:${node.source.line}` : ''}` : node.static ? 'from the static map' : 'observed at runtime'}
          {node.feature ? ` · feature ${node.feature}` : ''}
          {!node.runtime ? ' · never observed in this session' : ''}
        </div>
      </div>
      {(node.stateType || node.eventType || node.resultType) && (
        <div className="inspector__section mono">
          {node.stateType && (
            <div>
              <span className="muted">state </span>
              <span className="k-vm">{node.stateType}</span>
            </div>
          )}
          {node.eventType && (
            <div>
              <span className="muted">events </span>
              <span className="k-vm">{node.eventType}</span>
            </div>
          )}
          {node.resultType && (
            <div>
              <span className="muted">result </span>
              <span className="k-vm">{node.resultType}</span>
            </div>
          )}
        </div>
      )}
      {instance && !overview && <StateSection track={instance} t={t} instance={instances.length > 1} />}
      {inn.length > 0 && (
        <div className="inspector__section">
          <div className="sectionTitle">
            {inTitle[node.kind]} · {inn.length}
          </div>
          <ul className="msgList">
            {inn.map((e) => (
              <li key={e.id} className="msgList__item clickable" onClick={() => select({ type: 'node', id: e.from })}>
                <span className={`swatch k-${graph.nodes.get(e.from)?.kind ?? 'custom'}`} />
                <span className="mono">{graph.nodes.get(e.from)?.name}</span>
                <span className={`mono prov prov-${e.provenance}`}>{provenanceLabel(e)}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {out.length > 0 && (
        <div className="inspector__section">
          <div className="sectionTitle">
            {outTitle[node.kind]} · {out.length}
          </div>
          <ul className="msgList">
            {out.map((e) => (
              <li key={e.id} className="msgList__item clickable" onClick={() => select({ type: 'node', id: e.to })}>
                <span className={`swatch k-${graph.nodes.get(e.to)?.kind ?? 'custom'}`} />
                <span className="mono">{graph.nodes.get(e.to)?.name}</span>
                <span className={`mono prov prov-${e.provenance}`}>{provenanceLabel(e)}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {flows.length > 0 && node.kind !== 'viewModel' && !overview && (
        <div className="inspector__section">
          <div className="sectionTitle">Recent flows</div>
          <ul className="msgList">
            {flows.map((f) => (
              <li
                key={f.id}
                className="msgList__item clickable"
                onClick={() => {
                  select({ type: 'flow', id: f.id })
                  setPlayhead(f.requestedAt)
                }}
              >
                <span className={`swatch k-${f.kind === 'command' ? 'command' : f.kind}`} />
                <span className="mono">
                  #{f.id} {f.messageType}
                </span>
                <span className={`mono ${f.error ? 'k-error' : 'muted'}`}>
                  {f.status}
                  {f.durationUs !== undefined ? ` · ${formatDuration(f.durationUs)}` : ''}
                </span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {!overview && (
        <div className="inspector__actions">
          {subject === node.name ? (
          <button className="btn" onClick={() => setFilters({ subject: null })}>
            <X /> Show all events
          </button>
        ) : (
          <button className="btn primary" onClick={() => setFilters({ subject: node.name, eventsTab: 'log' })}>
            <Filter /> Filter events to this
          </button>
        )}
        </div>
      )}
    </>
  )
}
