import { Copy, Crosshair, Filter, PanelRightClose, X } from 'lucide-react'
import { useMemo } from 'react'

import { chainLabel, describeEvent, payloadOf } from '../../model/describe'
import { diffValues, changedFields } from '../../model/diff'
import { buildGraph, msgNodeId, vmNodeId, medianDuration, type Graph } from '../../model/graph'
import { median, previousState, type Flow, type SessionModel, type Track } from '../../model/session'
import { useStore } from '../../store/store'
import { formatClock, formatCount, formatDuration } from '../../trace/time'
import type { TraceEvent, Value } from '../../trace/types.gen'
import { toJsonText } from '../../trace/value'
import { ValueTree } from './ValueTree'
import './inspector.css'

export function Inspector() {
  const model = useStore((s) => s.model)!
  const version = useStore((s) => s.modelVersion)
  const selection = useStore((s) => s.selection)
  const select = useStore((s) => s.select)
  const setInspectorOpen = useStore((s) => s.setInspectorOpen)
  const staticMap = useStore((s) => s.staticMap)
  const graph = useMemo(() => buildGraph(model, staticMap), [model, version, staticMap])

  let where = ''
  let body: React.ReactNode
  if (!selection) {
    body = <SessionSummary model={model} />
  } else if (selection.type === 'event') {
    const event = model.events.find((e) => e.seq === selection.seq)
    where = 'Events'
    body = event ? <EventInspector model={model} event={event} graph={graph} /> : <Missing />
  } else if (selection.type === 'flow') {
    const flow = model.flows.get(selection.id)
    where = 'Timeline'
    body = flow ? <EventInspector model={model} event={keyEventOf(flow)} graph={graph} /> : <Missing />
  } else if (selection.type === 'vm') {
    const track = model.tracks.get(selection.key)
    where = 'Timeline'
    body = track ? <VmInspector model={model} track={track} graph={graph} /> : <Missing />
  } else {
    where = 'Map'
    body = <NodeInspector model={model} graph={graph} id={selection.id} />
  }

  return (
    <div className="inspector">
      <header className="inspector__header">
        <span className="sectionTitle">Inspector</span>
        {where && (
          <span className="muted">
            selected in <span className="pill">{where}</span>
          </span>
        )}
        <span className="band__spacer" />
        {selection && (
          <button className="btn ghost small" onClick={() => select(null)}>
            esc to clear <X />
          </button>
        )}
        <button className="btn ghost small" onClick={() => setInspectorOpen(false)} title="Close the inspector (i)" aria-label="Close the inspector">
          <PanelRightClose />
        </button>
      </header>
      <div className="inspector__body">{body}</div>
    </div>
  )
}

function Missing() {
  return <div className="empty">The selected item is no longer in the session.</div>
}

function keyEventOf(flow: Flow): TraceEvent {
  return flow.events.find((e) => e.kind === 'resultReceived') ?? flow.events[flow.events.length - 1]!
}

// ── Session (nothing selected) ───────────────────────────────────────────

function SessionSummary({ model }: { model: SessionModel }) {
  const s = model.session
  const flows = [...model.flows.values()]
  const durations = flows.map((f) => f.durationUs).filter((d): d is number => d !== undefined && d >= 0)
  return (
    <div className="inspector__section">
      <div className="sectionTitle">Session</div>
      <h2 className="mono inspector__title">{s.app ?? model.id}</h2>
      <div className="mono muted">
        {[s.environment, s.device ?? s.platform, s.recorder].filter(Boolean).join(' · ')}
      </div>
      <div className="tiles">
        <Tile value={formatCount(model.events.length)} label="events" />
        <Tile value={formatCount(flows.length)} label="flows" />
        <Tile value={String(model.tracks.size)} label="ViewModels" />
        <Tile value={String(model.errors.length)} label={model.errors.length === 1 ? 'error' : 'errors'} tone={model.errors.length ? 'error' : undefined} />
        <Tile value={formatClock(model.endT).slice(0, 8)} label="recorded" />
        <Tile value={durations.length ? formatDuration(median(durations)!) : '—'} label="median duration" />
      </div>
      <p className="muted">
        Select an event in the log, a span on the timeline, or a node on the map. <span className="kbd">↑</span>{' '}
        <span className="kbd">↓</span> step events, <span className="kbd">esc</span> clears.
      </p>
      {s.handlers.length > 0 && (
        <>
          <div className="sectionTitle" style={{ marginTop: 14 }}>
            Handlers · {s.handlers.length}
          </div>
          <ul className="plainList mono">
            {s.handlers.map((h) => (
              <li key={h.message}>
                <span className={`swatch k-${h.kind === 'command' ? 'command' : h.kind}`} /> {h.message}{' '}
                <span className="muted">→</span> <span className="k-handler">{h.handler}</span>
              </li>
            ))}
          </ul>
        </>
      )}
    </div>
  )
}

function Tile({ value, label, tone }: { value: string; label: string; tone?: 'error' | 'accent' }) {
  return (
    <div className="tile">
      <div className={`tile__value mono${tone === 'error' ? ' k-error' : tone === 'accent' ? ' k-read' : ''}`}>{value}</div>
      <div className="tile__label">{label}</div>
    </div>
  )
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
  const diff = prev ? diffValues(prev.value, (event as { next: Value }).next) : undefined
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
            <span key={c} className={c.startsWith('invalidation none') ? 'k-success' : ''}>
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
      </div>

      {event.kind === 'stateChanged' && diff && prev ? (
        <div className="inspector__section">
          <div className="sectionTitle">
            State diff <span className="mono dim">{changed.length ? changed.join(', ') : 'no change'}</span>
          </div>
          <div className="diffCols">
            <div>
              <div className="diffCols__title k-error">before · {formatClock(prev.t)}</div>
              <ValueTree value={prev.value} label={event.stateType} diff={diff} side="before" />
            </div>
            <div>
              <div className="diffCols__title k-success">after</div>
              <ValueTree value={event.next} label={event.stateType} diff={diff} side="after" />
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

      {flow && (
        <div className="inspector__section">
          <div className="sectionTitle">Causal chain</div>
          <Chain model={model} flow={flow} current={event} />
        </div>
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
        const { title, detail } = chainLabel(model, e)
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
                <span className={`mono ${colorClass}`}>{title}</span>
                <span className="mono muted chain__detail">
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

// ── ViewModel instance ──────────────────────────────────────────────────

function VmInspector({ model, track, graph }: { model: SessionModel; track: Track; graph: Graph }) {
  const setFilters = useStore((s) => s.setFilters)
  const filters = useStore((s) => s.filters)
  const focusMapNode = useStore((s) => s.focusMapNode)
  const latest = track.states[track.states.length - 1]
  const node = graph.nodes.get(vmNodeId(track.vm.type))
  const messages = new Map<string, { count: number; kind: Flow['kind']; errors: number }>()
  for (const f of track.flows) {
    const m = messages.get(f.messageType) ?? { count: 0, kind: f.kind, errors: 0 }
    m.count++
    if (f.error) m.errors++
    messages.set(f.messageType, m)
  }
  const med = median(track.stats.durations)
  const filtered = filters.vmKey === track.key
  void model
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
      {latest && (
        <div className="inspector__section">
          <div className="sectionTitle">
            State {track.disposedAt === undefined ? 'now' : 'at disposal'} <span className="mono k-success">{latest.stateType}</span>
          </div>
          <ValueTree value={latest.value} label={latest.stateType} expandDepth={2} />
        </div>
      )}
      <div className="inspector__section">
        <div className="sectionTitle">Dispatched messages · {messages.size}</div>
        <ul className="msgList">
          {[...messages.entries()].map(([type, m]) => {
            const edge = graph.edges.get(`${vmNodeId(track.vm.type)}→${msgNodeId(type)}`)
            return (
              <li key={type} className="msgList__item">
                <span className={`swatch k-${m.kind === 'command' ? 'command' : m.kind}`} />
                <span className="mono">{type}</span>
                <span className="mono muted">
                  ×{m.count}
                  {m.errors ? <span className="k-error"> · {m.errors} err</span> : null}
                </span>
                <span className={`mono prov prov-${edge?.provenance ?? 'confirmed'}`}>{edge?.provenance ?? 'confirmed'}</span>
              </li>
            )
          })}
        </ul>
      </div>
      <div className="tiles">
        <Tile value={String(track.stats.dispatches)} label="dispatches" />
        <Tile value={String(track.stats.errors)} label={track.stats.errors === 1 ? 'error' : 'errors'} tone={track.stats.errors ? 'error' : undefined} />
        <Tile value={med !== undefined ? formatDuration(med) : '—'} label="median duration" />
        <Tile value={String(track.stats.watches)} label={track.stats.watches === 1 ? 'watch stream' : 'watch streams'} tone="accent" />
      </div>
      <div className="inspector__actions">
        <button className={`btn${filtered ? '' : ' primary'}`} onClick={() => setFilters({ vmKey: filtered ? null : track.key })}>
          <Filter /> {filtered ? 'Release timeline filter' : 'Filter timeline to this'}
        </button>
        {node && (
          <button className="btn" onClick={() => focusMapNode(node.id)}>
            <Crosshair /> Show on map
          </button>
        )}
      </div>
    </>
  )
}

// ── Map node ─────────────────────────────────────────────────────────────

function NodeInspector({ model, graph, id }: { model: SessionModel; graph: Graph; id: string }) {
  const setFilters = useStore((s) => s.setFilters)
  const select = useStore((s) => s.select)
  const setPlayhead = useStore((s) => s.setPlayhead)
  const node = graph.nodes.get(id)
  if (!node) return <Missing />
  const stats = graph.stats.get(id)
  const med = medianDuration(stats)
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
  const flows = [...model.flows.values()]
    .filter((f) => (node.kind === 'viewModel' ? f.vm.type === node.name : node.kind === 'handler' ? f.handler === node.name : f.messageType === node.name))
    .slice(-8)
    .reverse()
  const instances = node.kind === 'viewModel' ? [...model.tracks.values()].filter((t) => t.vm.type === node.name) : []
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
      {stats && (
        <div className="tiles">
          <Tile value={String(stats.dispatches)} label="dispatches" />
          <Tile value={String(stats.errors)} label={stats.errors === 1 ? 'error' : 'errors'} tone={stats.errors ? 'error' : undefined} />
          <Tile value={med !== undefined ? formatDuration(med) : '—'} label="median duration" />
          <Tile value={String(stats.watches)} label="watch streams" tone="accent" />
        </div>
      )}
      {instances.length > 0 && (
        <div className="inspector__section">
          <div className="sectionTitle">Instances · {instances.length}</div>
          <ul className="msgList">
            {instances.map((t) => (
              <li key={t.key} className="msgList__item clickable" onClick={() => select({ type: 'vm', key: t.key })}>
                <span className="swatch k-vm" />
                <span className="mono">#{t.vm.id}</span>
                <span className="mono muted">
                  {t.disposedAt === undefined ? 'alive' : `disposed ${formatClock(t.disposedAt).slice(3)}`} · {t.stats.dispatches} dispatches
                </span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {(out.length > 0 || inn.length > 0) && (
        <div className="inspector__section">
          <div className="sectionTitle">Edges · {out.length + inn.length}</div>
          <ul className="msgList">
            {inn.map((e) => (
              <li key={e.id} className="msgList__item clickable" onClick={() => select({ type: 'node', id: e.from })}>
                <span className="mono muted">←</span>
                <span className="mono">{graph.nodes.get(e.from)?.name}</span>
                <span className={`mono prov prov-${e.provenance}`}>{e.provenance}</span>
              </li>
            ))}
            {out.map((e) => (
              <li key={e.id} className="msgList__item clickable" onClick={() => select({ type: 'node', id: e.to })}>
                <span className="mono muted">→</span>
                <span className="mono">{graph.nodes.get(e.to)?.name}</span>
                <span className={`mono prov prov-${e.provenance}`}>{e.provenance}</span>
              </li>
            ))}
          </ul>
        </div>
      )}
      {flows.length > 0 && (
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
      <div className="inspector__actions">
        <button
          className="btn primary"
          onClick={() => {
            setFilters({ search: node.name, eventsTab: 'log' })
          }}
        >
          <Filter /> Filter events to this
        </button>
      </div>
    </>
  )
}
