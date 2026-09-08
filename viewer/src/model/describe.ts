// Human descriptions of events for tables, tooltips, and the inspector.
import type { TraceEvent } from '../trace/types.gen'
import { describeError, errorOf, isAsyncError, summarize } from '../trace/value'
import { changedFields, diffValues } from './diff'
import { flowOfEvent, previousState, vmKey, type Flow, type SessionModel } from './session'

export interface EventDescription {
  /** CSS class carrying the semantic color (`k-command`, `k-error`...). */
  kindClass: string
  /**
   * The class the event is about — the message of a flow event, the
   * state/event type of a ViewModel event, the ViewModel of a lifecycle
   * event. The first thing to read in a row.
   */
  subject: string
  /** What happened to it: outcome, handler, result, field count… */
  detail: string
  owner: string
  ownerKey: string | null
  flowId: number | null
  durationUs: number | null
  isError: boolean
  flow: Flow | undefined
}

export function flowKindClass(flow: Flow | undefined): string {
  if (!flow) return 'k-custom'
  return flow.kind === 'command' ? 'k-command' : flow.kind === 'read' ? 'k-read' : 'k-watch'
}

export function describeEvent(model: SessionModel, event: TraceEvent): EventDescription {
  const flow = flowOfEvent(model, event)
  const vm = 'vm' in event ? event.vm : flow?.vm
  const owner = vm ? vm.type : ''
  const ownerKey = vm ? vmKey(vm) : null
  const flowId = flow?.id ?? ('dispatchId' in event ? event.dispatchId ?? null : null)
  const base = { owner, ownerKey, flowId, flow, durationUs: null as number | null, isError: false }
  const message = flow?.messageType ?? ''
  switch (event.kind) {
    case 'viewModelCreated':
      return { ...base, kindClass: 'k-vm', subject: event.vm.type, detail: `created · ${event.stateType}` }
    case 'viewModelDisposed':
      return { ...base, kindClass: 'k-vm', subject: event.vm.type, detail: 'disposed' }
    case 'stateChanged': {
      const prev = previousState(model, event)
      const n = prev ? changedFields(diffValues(prev.value, event.next)).length : null
      return {
        ...base,
        kindClass: 'k-vm',
        subject: event.stateType,
        detail: n === null ? 'first state' : `${n} ${n === 1 ? 'field' : 'fields'} changed`,
      }
    }
    case 'eventSent':
      return { ...base, kindClass: 'k-vm', subject: event.eventType, detail: event.buffered ? 'buffered' : 'delivered' }
    case 'dispatchRequested':
      return {
        ...base,
        kindClass: flowKindClass(flow),
        subject: event.message.type,
        // The default policy (concurrent) goes without saying.
        detail: [
          event.policy.type !== 'concurrent' ? `${event.policy.type}${event.policy.debounceMs ? ` ${event.policy.debounceMs} ms` : ''}` : '',
          event.optimistic ? 'optimistic' : '',
        ]
          .filter(Boolean)
          .join(' · '),
      }
    case 'policyOutcome':
      return {
        ...base,
        kindClass: 'k-policy',
        subject: message,
        detail: `${event.decision}${event.winnerDispatchId !== undefined ? ` · winner #${event.winnerDispatchId}` : ''}`,
      }
    case 'dispatchSent':
      return {
        ...base,
        kindClass: flowKindClass(flow),
        subject: event.message.type,
        detail: event.handler ? `→ ${event.handler}` : '→ mediator',
      }
    case 'resultReceived': {
      const error = isAsyncError(event.result)
      const inv = event.invalidation !== 'none' ? ` · invalidation ${event.invalidation}` : ''
      const what = error ? describeError(errorOf(event.result)) : summarize(event.result)
      return {
        ...base,
        kindClass: error ? 'k-error' : 'k-success',
        subject: message,
        detail: `${error ? `AsyncError · ${what}` : what}${inv}`,
        durationUs: flow?.durationUs ?? null,
        isError: error,
      }
    }
    case 'watchStarted':
      return {
        ...base,
        kindClass: 'k-watch',
        subject: event.query.type,
        detail: event.replacedPrevious ? 'replaced previous' : event.handler ? `→ ${event.handler}` : '',
      }
    case 'watchEmission': {
      const error = isAsyncError(event.state)
      return {
        ...base,
        kindClass: error ? 'k-error' : 'k-watch',
        subject: message,
        detail: error
          ? `AsyncError · ${describeError(errorOf(event.state))}`
          : summarize(event.state).replace(/^AsyncData<[^>]*>>? ?·? ?/, '') || 'emission',
        isError: error,
      }
    }
    case 'watchEnded':
      return {
        ...base,
        kindClass: 'k-watch',
        subject: message,
        detail: `reason ${event.reason}`,
        durationUs: flow?.durationUs ?? null,
      }
    case 'custom': {
      const keys = Object.keys(event.data)
      return { ...base, kindClass: 'k-custom', subject: event.name, detail: keys.slice(0, 3).join(', ') }
    }
    default:
      return { ...base, kindClass: 'k-custom', subject: (event as { kind: string }).kind, detail: '' }
  }
}

/** The text a search box matches against: everything a row shows, plus the flow's names. */
export function searchTextOf(event: TraceEvent, d: EventDescription): string {
  return [event.kind, d.subject, d.detail, d.owner, d.flow?.messageType ?? '', d.flow?.handler ?? '', d.flowId !== null ? `#${d.flowId}` : '']
    .join(' ')
    .toLowerCase()
}

/** The payload an event carries, for the inspector tree. */
export function payloadOf(event: TraceEvent): { label: string; value: unknown } | null {
  switch (event.kind) {
    case 'viewModelCreated':
      return { label: event.stateType, value: event.state }
    case 'stateChanged':
      return { label: event.stateType, value: event.next }
    case 'eventSent':
      return { label: event.eventType, value: event.event }
    case 'dispatchRequested':
    case 'dispatchSent':
      return { label: event.message.type, value: { $type: event.message.type, ...event.message.params } }
    case 'resultReceived':
      return { label: event.result.$type, value: event.result }
    case 'watchStarted':
      return { label: event.query.type, value: { $type: event.query.type, ...event.query.params } }
    case 'watchEmission':
      return { label: event.state.$type, value: event.state }
    case 'custom':
      return { label: event.name, value: { $type: 'data', ...event.data } }
    default:
      return null
  }
}

/** Short labels for the flow's causal chain. */
export function chainLabel(model: SessionModel, event: TraceEvent): { title: string; detail: string } {
  const d = describeEvent(model, event)
  switch (event.kind) {
    case 'dispatchRequested':
      return { title: `dispatchRequested #${event.dispatchId}`, detail: `${event.vm.type} · ${event.message.type}` }
    case 'policyOutcome': {
      const flow = d.flow
      const why =
        event.decision === 'immediate'
          ? 'no flow in progress'
          : event.decision === 'dropped'
            ? `run #${event.winnerDispatchId} in flight — takes its result`
            : event.decision === 'debounced'
              ? `joined the ${flow?.policy?.debounceMs ?? ''} ms window`
              : 'queued behind the run in flight'
      return { title: `policyOutcome ${event.decision}`, detail: why }
    }
    case 'dispatchSent':
      return { title: `dispatchSent → ${event.handler ?? 'mediator'}`, detail: event.message.type }
    case 'resultReceived':
      return {
        title: `resultReceived ${event.result.$type}`,
        detail: `invalidation ${event.invalidation}${event.wasOptimistic ? ' · optimistic' : ''}`,
      }
    case 'watchStarted':
      return { title: `watchStarted #${event.dispatchId}`, detail: `${event.vm.type} · ${event.query.type}` }
    case 'watchEmission':
      return { title: `watchEmission ${event.state.$type}`, detail: d.detail }
    case 'watchEnded':
      return { title: `watchEnded ${event.reason}`, detail: '' }
    case 'viewModelDisposed':
      return { title: 'viewModelDisposed', detail: 'flow closed by disposal' }
    default:
      return { title: event.kind, detail: d.detail }
  }
}
