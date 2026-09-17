// The derived session model: events grouped into flows (by dispatchId),
// tracks (by ViewModel instance), and state histories — built once from a
// file, or incrementally as live batches arrive (`applyEvents`).
//
// The model is mutable and versioned: components read `version` to know
// when to re-render, which keeps a 100k-event live session cheap.
import type {
  AsyncValue,
  DispatchRequestedEvent,
  Policy,
  PolicyDecision,
  RunInvalidation,
  TraceEvent,
  TraceSession,
  Value,
  VmRef,
  WatchEndReason,
  WatchStartedEvent,
} from '../trace/types.gen'
import { isAsyncError } from '../trace/value'

export type FlowKind = 'command' | 'read' | 'watch'

export type FlowStatus =
  | 'requested' // run/read: requested, not yet dispatched (debounced / queued)
  | 'inflight' // dispatched, awaiting the result
  | 'done' // result received (data)
  | 'failed' // result received (error), or watch emitted a soft error last
  | 'dropped' // policy dropped it
  | 'active' // watch: live subscription
  | 'ended' // watch: ended
  | 'failedToStart' // watch: never live

export interface Emission {
  seq: number
  t: number
  state: AsyncValue
}

export interface Flow {
  id: number
  kind: FlowKind
  vm: VmRef
  messageType: string
  params: Record<string, Value>
  key: string
  policy?: Policy
  optimistic?: boolean
  handler?: string
  /** t of dispatchRequested / watchStarted. */
  requestedAt: number
  decision?: PolicyDecision
  winnerDispatchId?: number
  sentAt?: number
  resultAt?: number
  result?: AsyncValue
  invalidation?: RunInvalidation
  wasOptimistic?: boolean
  replacedPrevious?: boolean
  emissions: Emission[]
  endedAt?: number
  endReason?: WatchEndReason
  /** Every event of the flow, in seq order. */
  events: TraceEvent[]
  status: FlowStatus
  /** run/read: `resultAt − sentAt`; watch: `endedAt − requestedAt`. */
  durationUs?: number
  error: boolean
}

export interface StateSnapshot {
  seq: number
  t: number
  stateType: string
  value: Value
}

export interface Track {
  key: string
  vm: VmRef
  createdAt?: number
  disposedAt?: number
  flows: Flow[]
  states: StateSnapshot[]
  /** eventSent events of this ViewModel. */
  sentEvents: TraceEvent[]
  /** Every event attributed to this ViewModel, in seq order. */
  events: TraceEvent[]
  stats: TrackStats
}

export interface TrackStats {
  dispatches: number
  errors: number
  watches: number
  debounced: number
  dropped: number
  superseded: number
  durations: number[]
}

export interface SessionModel {
  id: string
  session: TraceSession
  events: TraceEvent[]
  flows: Map<number, Flow>
  tracks: Map<string, Track>
  /** Message type → handler type, from the header's registry. */
  handlers: Map<string, { handler: string; kind: 'command' | 'read' | 'watch' }>
  /**
   * Errors: resultReceived / watchEmission events carrying an AsyncError — a
   * flow's failure — and uncaughtError events, in seq order.
   */
  errors: TraceEvent[]
  /** t of the last event. */
  endT: number
  lastSeq: number
  version: number
}

export function vmKey(vm: VmRef): string {
  return `${vm.type}#${vm.id}`
}

export function vmKeyOrNull(vm: VmRef | undefined): string | null {
  return vm ? vmKey(vm) : null
}

export function emptyStats(): TrackStats {
  return { dispatches: 0, errors: 0, watches: 0, debounced: 0, dropped: 0, superseded: 0, durations: [] }
}

export function createSession(session: TraceSession, id = session.id): SessionModel {
  return {
    id,
    session,
    events: [],
    flows: new Map(),
    tracks: new Map(),
    handlers: new Map(session.handlers.map((h) => [h.message, { handler: h.handler, kind: h.kind }])),
    errors: [],
    endT: 0,
    lastSeq: 0,
    version: 0,
  }
}

export function buildSession(session: TraceSession, events: TraceEvent[], id?: string): SessionModel {
  const model = createSession(session, id)
  applyEvents(model, events)
  return model
}

/** Appends events (already in seq order); duplicates (seq ≤ lastSeq) are ignored. Returns how many were applied. */
export function applyEvents(model: SessionModel, events: TraceEvent[]): number {
  let applied = 0
  for (const event of events) {
    if (event.seq <= model.lastSeq) continue
    applyEvent(model, event)
    applied++
  }
  if (applied > 0) model.version++
  return applied
}

function trackFor(model: SessionModel, vm: VmRef): Track {
  const key = vmKey(vm)
  let track = model.tracks.get(key)
  if (!track) {
    track = { key, vm, flows: [], states: [], sentEvents: [], events: [], stats: emptyStats() }
    model.tracks.set(key, track)
  }
  return track
}

function applyEvent(model: SessionModel, event: TraceEvent): void {
  model.events.push(event)
  model.lastSeq = event.seq
  if (event.t > model.endT) model.endT = event.t

  const vm = 'vm' in event ? event.vm : undefined
  const track = vm ? trackFor(model, vm) : undefined
  track?.events.push(event)

  switch (event.kind) {
    case 'viewModelCreated': {
      track!.createdAt = event.t
      track!.states.push({ seq: event.seq, t: event.t, stateType: event.stateType, value: event.state })
      break
    }
    case 'viewModelDisposed': {
      track!.disposedAt = event.t
      // Flows still open on this ViewModel end here (a debounced run that
      // never dispatched, a watch without its end event).
      for (const flow of track!.flows) {
        if (flow.status === 'requested' || flow.status === 'inflight' || flow.status === 'active') {
          flow.status = flow.kind === 'watch' ? 'ended' : 'dropped'
          flow.endedAt ??= event.t
          flow.events.push(event)
        }
      }
      break
    }
    case 'stateChanged': {
      track!.states.push({ seq: event.seq, t: event.t, stateType: event.stateType, value: event.next })
      break
    }
    case 'eventSent': {
      track!.sentEvents.push(event)
      break
    }
    case 'dispatchRequested': {
      const flow = newRunFlow(event)
      flow.handler = model.handlers.get(event.message.type)?.handler
      model.flows.set(flow.id, flow)
      track!.flows.push(flow)
      track!.stats.dispatches++
      break
    }
    case 'policyOutcome': {
      const flow = model.flows.get(event.dispatchId)
      if (!flow) break
      flow.events.push(event)
      flow.decision = event.decision
      flow.winnerDispatchId = event.winnerDispatchId
      const owner = model.tracks.get(vmKey(flow.vm))
      if (event.decision === 'dropped') {
        flow.status = 'dropped'
        flow.endedAt = event.t
        if (owner) owner.stats.dropped++
      } else if (event.decision === 'debounced') {
        if (owner) owner.stats.debounced++
      }
      attributeToTrack(model, event, flow)
      break
    }
    case 'dispatchSent': {
      const flow = model.flows.get(event.dispatchId)
      if (!flow) break
      flow.events.push(event)
      flow.sentAt = event.t
      flow.status = 'inflight'
      if (event.handler) flow.handler = event.handler
      attributeToTrack(model, event, flow)
      break
    }
    case 'resultReceived': {
      const flow = model.flows.get(event.dispatchId)
      if (!flow) break
      flow.events.push(event)
      flow.resultAt = event.t
      flow.result = event.result
      flow.invalidation = event.invalidation
      flow.wasOptimistic = event.wasOptimistic
      flow.error = isAsyncError(event.result)
      flow.status = flow.error ? 'failed' : 'done'
      flow.endedAt = event.t
      if (flow.sentAt !== undefined) flow.durationUs = event.t - flow.sentAt
      const owner = model.tracks.get(vmKey(flow.vm))
      if (owner) {
        if (flow.error) owner.stats.errors++
        if (flow.durationUs !== undefined) owner.stats.durations.push(flow.durationUs)
        if (event.invalidation === 'superseded') owner.stats.superseded++
      }
      if (flow.error) model.errors.push(event)
      attributeToTrack(model, event, flow)
      break
    }
    case 'watchStarted': {
      const flow = newWatchFlow(event)
      flow.handler = event.handler ?? model.handlers.get(event.query.type)?.handler
      model.flows.set(flow.id, flow)
      track!.flows.push(flow)
      track!.stats.watches++
      break
    }
    case 'watchEmission': {
      const flow = model.flows.get(event.dispatchId)
      if (!flow) break
      flow.events.push(event)
      flow.emissions.push({ seq: event.seq, t: event.t, state: event.state })
      const error = isAsyncError(event.state)
      flow.error = error
      if (error) {
        model.errors.push(event)
        const owner = model.tracks.get(vmKey(flow.vm))
        if (owner) owner.stats.errors++
      }
      attributeToTrack(model, event, flow)
      break
    }
    case 'watchEnded': {
      const flow = model.flows.get(event.dispatchId)
      if (!flow) break
      flow.events.push(event)
      flow.endedAt = event.t
      flow.endReason = event.reason
      flow.status = event.reason === 'failedToStart' ? 'failedToStart' : 'ended'
      flow.durationUs = event.t - flow.requestedAt
      attributeToTrack(model, event, flow)
      break
    }
    case 'custom':
      break
    case 'uncaughtError':
      // No ViewModel, no flow: only the error list knows it.
      model.errors.push(event)
      break
    default:
      // Unknown kinds (a newer producer): kept in `events`, rendered generically.
      break
  }
}

/** Flow events that arrived without a `vm` still belong to the flow's track. */
function attributeToTrack(model: SessionModel, event: TraceEvent, flow: Flow): void {
  if ('vm' in event && event.vm) return
  model.tracks.get(vmKey(flow.vm))?.events.push(event)
}

function newRunFlow(event: DispatchRequestedEvent): Flow {
  return {
    id: event.dispatchId,
    kind: event.messageKind,
    vm: event.vm,
    messageType: event.message.type,
    params: event.message.params,
    key: event.key,
    policy: event.policy,
    optimistic: event.optimistic,
    requestedAt: event.t,
    emissions: [],
    events: [event],
    status: 'requested',
    error: false,
  }
}

function newWatchFlow(event: WatchStartedEvent): Flow {
  return {
    id: event.dispatchId,
    kind: 'watch',
    vm: event.vm,
    messageType: event.query.type,
    params: event.query.params,
    key: event.key,
    replacedPrevious: event.replacedPrevious,
    requestedAt: event.t,
    emissions: [],
    events: [event],
    status: 'active',
    error: false,
  }
}

// ── Queries ──────────────────────────────────────────────────────────────

/**
 * The events that describe what is alive at the end of the model: for each
 * ViewModel not disposed, its creation and its last state; for each flow
 * still open — requested, in flight, or a live watch — its events so far,
 * a watch keeping only its last emission. Real events, re-timed to `t = 0`
 * and in seq order: what a view restarting mid-session needs, so instances,
 * their state, and live watches do not vanish until their next event.
 */
export function aliveEvents(model: SessionModel): TraceEvent[] {
  const kept = new Map<number, TraceEvent>()
  for (const track of model.tracks.values()) {
    if (track.disposedAt !== undefined) continue
    let created: TraceEvent | undefined
    let lastState: TraceEvent | undefined
    for (const e of track.events) {
      if (e.kind === 'viewModelCreated') created = e
      else if (e.kind === 'stateChanged') lastState = e
    }
    if (created) kept.set(created.seq, created)
    if (lastState) kept.set(lastState.seq, lastState)
  }
  for (const flow of model.flows.values()) {
    if (flow.status !== 'requested' && flow.status !== 'inflight' && flow.status !== 'active') continue
    let lastEmission: TraceEvent | undefined
    for (const e of flow.events) {
      if (e.kind === 'watchEmission') lastEmission = e
      else kept.set(e.seq, e)
    }
    if (lastEmission) kept.set(lastEmission.seq, lastEmission)
  }
  return [...kept.values()].sort((a, b) => a.seq - b.seq).map((e) => ({ ...e, t: 0 }))
}

/** The flow an event belongs to, if any. */
export function flowOfEvent(model: SessionModel, event: TraceEvent): Flow | undefined {
  return 'dispatchId' in event && event.dispatchId !== undefined ? model.flows.get(event.dispatchId) : undefined
}

/** The previous state snapshot of the ViewModel before `event` (a stateChanged), or undefined. */
export function previousState(model: SessionModel, event: TraceEvent): StateSnapshot | undefined {
  if (event.kind !== 'stateChanged') return undefined
  const track = model.tracks.get(vmKey(event.vm))
  if (!track) return undefined
  const i = track.states.findIndex((s) => s.seq === event.seq)
  return i > 0 ? track.states[i - 1] : undefined
}

/** Last state of each live ViewModel at time `t` (for "system state at playhead"). */
export function stateAt(track: Track, t: number): StateSnapshot | undefined {
  let last: StateSnapshot | undefined
  for (const s of track.states) {
    if (s.t > t) break
    last = s
  }
  return last
}

export function median(values: number[]): number | undefined {
  if (values.length === 0) return undefined
  const sorted = [...values].sort((a, b) => a - b)
  const mid = Math.floor(sorted.length / 2)
  return sorted.length % 2 === 1 ? sorted[mid]! : (sorted[mid - 1]! + sorted[mid]!) / 2
}

/** Tracks in creation order. */
export function tracksOf(model: SessionModel): Track[] {
  return [...model.tracks.values()].sort((a, b) => (a.createdAt ?? 0) - (b.createdAt ?? 0) || a.vm.id - b.vm.id)
}

/** The message type of a flow event, for table subjects. */
export function messageTypeOf(event: TraceEvent): string | undefined {
  switch (event.kind) {
    case 'dispatchRequested':
    case 'dispatchSent':
      return event.message.type
    case 'watchStarted':
      return event.query.type
    default:
      return undefined
  }
}
