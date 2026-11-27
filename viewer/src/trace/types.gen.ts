/* eslint-disable */
// GENERATED from chassis_trace/trace.schema.json — do not edit.
// Regenerate with `npm run gen:types`.

export type HandlerKind = 'command' | 'read' | 'watch'
/**
 * One event, discriminated by `kind`.
 */
export type TraceEvent =
  | ViewModelCreatedEvent
  | ViewModelDisposedEvent
  | StateChangedEvent
  | EventSentEvent
  | DispatchRequestedEvent
  | PolicyOutcomeEvent
  | DispatchSentEvent
  | ResultReceivedEvent
  | WatchStartedEvent
  | WatchEmissionEvent
  | WatchEndedEvent
  | CustomEvent
  | UncaughtErrorEvent
/**
 * Any Dart value, encoded best-effort by ValueEncoder (TRACE_FORMAT.md § Values).
 */
export type Value = null | boolean | number | string | Value[] | ValueObject
export type DispatchKind = 'command' | 'read'
export type PolicyDecision = 'immediate' | 'debounced' | 'dropped' | 'queued'
/**
 * An encoded Async<T>: `$type` is `AsyncData<T>`, `AsyncLoading<T>` or `AsyncError<T>`.
 */
export type AsyncValue = AsyncDataValue | AsyncLoadingValue | AsyncErrorValue
export type RunInvalidation = 'none' | 'superseded' | 'disposed'
export type WatchEndReason = 'done' | 'cancelled' | 'replaced' | 'disposed' | 'failedToStart'
/**
 * Where an uncaught error came from: `framework` — reported through FlutterError.onError (a build, layout, paint, or gesture callback threw); `isolate` — left unhandled in the root isolate (PlatformDispatcher.onError); `manual` — handed over by the app (Telemetry.error).
 */
export type UncaughtErrorSource = 'framework' | 'isolate' | 'manual'

/**
 * A chassis telemetry trace: session header plus events, version 1. The contract between chassis_telemetry (producer) and the chassis viewer (consumer) — see TRACE_FORMAT.md. Readers ignore unknown fields and tolerate unknown enum values; breaking changes bump `version`.
 */
export interface TraceDocument {
  format: 'chassis-trace'
  version: 1
  session: TraceSession
  events: TraceEvent[]
}
export interface TraceSession {
  /**
   * Unique id of the recording session.
   */
  id: string
  /**
   * Wall-clock instant of t = 0 (UTC, ISO 8601).
   */
  startedAt: string
  app?: string
  environment?: string
  device?: string
  /**
   * android, iOS, macOS, windows, linux, fuchsia, web.
   */
  platform?: string
  debug?: boolean
  /**
   * Producer, e.g. `chassis_telemetry 0.1.0`.
   */
  recorder?: string
  labels?: {
    [k: string]: string
  }
  handlers: TraceHandler[]
  /**
   * Optional chassis-map document for this build, sent at initialization and retained with the session. See chassis_builder/MAP_FORMAT.md.
   */
  staticMap?: {
    [k: string]: unknown
  }
}
/**
 * One entry of the mediator's handler registry.
 */
export interface TraceHandler {
  message: string
  handler: string
  kind: HandlerKind
}
/**
 * A ViewModel was constructed; `state` is its initial state.
 */
export interface ViewModelCreatedEvent {
  seq: number
  t: number
  kind: 'viewModelCreated'
  vm: VmRef
  stateType: string
  state: Value
}
/**
 * Identity of one ViewModel instance within the session.
 */
export interface VmRef {
  type: string
  id: number
}
/**
 * An encoded object: `$type` names the Dart runtime type; fields are spread alongside. `$repr` is a toString fallback, `$value` a non-map toJson result, `$entries` the pairs of a non-string-keyed map. `$truncated` marks a cap (depth or items, with `omitted`), `$redacted` a secret-named key's value.
 */
export interface ValueObject {
  $type?: string
  $repr?: string
  $value?: Value
  $entries?: [Value, Value][]
  $truncated?: 'depth' | 'items'
  omitted?: number
  $redacted?: true
  [k: string]: Value | undefined
}
export interface ViewModelDisposedEvent {
  seq: number
  t: number
  kind: 'viewModelDisposed'
  vm: VmRef
}
/**
 * `setState` was called; `next` is the new state. The previous state is the ViewModel's last `next` (or its creation `state`).
 */
export interface StateChangedEvent {
  seq: number
  t: number
  kind: 'stateChanged'
  vm: VmRef
  stateType: string
  next: Value
}
/**
 * `sendEvent` was called. `buffered`: no listener yet, the event was buffered for the first one.
 */
export interface EventSentEvent {
  seq: number
  t: number
  kind: 'eventSent'
  vm: VmRef
  eventType: string
  event: Value
  buffered: boolean
}
/**
 * A `run` (command) or `read` (read query) was called on a ViewModel; mints `dispatchId`.
 */
export interface DispatchRequestedEvent {
  seq: number
  t: number
  kind: 'dispatchRequested'
  vm: VmRef
  dispatchId: number
  message: MessageRef
  messageKind: DispatchKind
  /**
   * The run key (defaults to the message type).
   */
  key: string
  policy: Policy
  optimistic: boolean
}
/**
 * A dispatched command or query: its type and its `params`.
 */
export interface MessageRef {
  type: string
  params: Fields
}
/**
 * A string-keyed map of encoded values.
 */
export interface Fields {
  [k: string]: Value
}
/**
 * The RunPolicy of a run/read.
 */
export interface Policy {
  type: 'concurrent' | 'restartable' | 'droppable' | 'sequential'
  /**
   * Restartable only: the debounce window.
   */
  debounceMs?: number
}
/**
 * How the RunPolicy arbitrated the request. `dropped` ends the flow (`winnerDispatchId` names the in-flight run whose result it takes).
 */
export interface PolicyOutcomeEvent {
  seq: number
  t: number
  kind: 'policyOutcome'
  vm?: VmRef
  dispatchId: number
  decision: PolicyDecision
  winnerDispatchId?: number
}
/**
 * The message crossed to the mediator. `handler` is known when the recorder was installed through `Chassis.initialize`.
 */
export interface DispatchSentEvent {
  seq: number
  t: number
  kind: 'dispatchSent'
  vm?: VmRef
  dispatchId: number
  message: MessageRef
  handler?: string
}
/**
 * The run completed (AsyncData or AsyncError — never loading). `invalidation` says whether the callbacks saw it. Duration = t − t(dispatchSent of the same flow).
 */
export interface ResultReceivedEvent {
  seq: number
  t: number
  kind: 'resultReceived'
  vm?: VmRef
  dispatchId: number
  result: AsyncValue
  invalidation: RunInvalidation
  wasOptimistic: boolean
}
export interface AsyncDataValue {
  $type: string
  value: Value
}
export interface AsyncLoadingValue {
  $type: string
  previous: null | AsyncDataValue
}
export interface AsyncErrorValue {
  $type: string
  error: Value
  stackTrace: string | null
  previous: null | AsyncDataValue
}
/**
 * `watch` was called; mints `dispatchId` for the subscription. `replacedPrevious`: an active watch on the same key was cancelled.
 */
export interface WatchStartedEvent {
  seq: number
  t: number
  kind: 'watchStarted'
  vm: VmRef
  dispatchId: number
  query: MessageRef
  key: string
  replacedPrevious: boolean
  handler?: string
}
/**
 * The watched stream emitted (AsyncData) or errored softly (AsyncError carrying the last data in `previous`).
 */
export interface WatchEmissionEvent {
  seq: number
  t: number
  kind: 'watchEmission'
  vm?: VmRef
  dispatchId: number
  state: AsyncValue
}
export interface WatchEndedEvent {
  seq: number
  t: number
  kind: 'watchEnded'
  vm?: VmRef
  dispatchId: number
  reason: WatchEndReason
}
/**
 * `Telemetry.log(name, data)` — infrastructure signals, system events, business annotations.
 */
export interface CustomEvent {
  seq: number
  t: number
  kind: 'custom'
  name: string
  data: Fields
}
/**
 * An error nobody caught, outside any flow (no `vm`, no `dispatchId`): recorded by default (`TelemetryRecorder(captureUncaughtErrors: false)` opts out) or handed over by the app (`Telemetry.error`). `fatal` follows Dart's distinction (an Error is a bug, an Exception an expected failure). `library` and `context` are the framework's words for where it caught the error. `coalesced` counts the identical errors (same source, type, message, context) dropped since the previous recorded one because they came within the recorder's repeat window.
 */
export interface UncaughtErrorEvent {
  seq: number
  t: number
  kind: 'uncaughtError'
  source: UncaughtErrorSource
  error: Value
  stackTrace: string | null
  fatal: boolean
  /**
   * The framework library that reported it, e.g. `widgets library`.
   */
  library?: string
  /**
   * What the framework was doing, e.g. `building TodoList`.
   */
  context?: string
  coalesced: number
}
