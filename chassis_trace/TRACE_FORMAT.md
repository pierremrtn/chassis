# chassis trace format — version 1

The trace is the primitive of chassis telemetry: a chronological, causally
linked sequence of typed events recorded from a running chassis app. It is
what the viewer renders, what a flight recorder persists, and what a coding
agent reads as a complete, unambiguous bug report. `chassis_telemetry`
produces it; everything else consumes it. The machine-readable contract is
[`trace.schema.json`](trace.schema.json) (JSON Schema 2020-12); the viewer's
TypeScript types are generated from it.

## Compatibility rules

- `format` is always `chassis-trace`; `version` is an integer.
- Additive changes — a new optional field, a new enum value, a new event
  kind — **do not bump** `version`. Readers must ignore unknown fields and
  tolerate unknown enum values and kinds (render them generically).
- Breaking changes (a removed or retyped field, a changed envelope) bump
  `version`. A reader rejects documents newer than it supports.

## Documents

Two wire forms carry the same content.

**JSON document** — one object, the whole trace (files written at once,
`MemorySink` dumps, "Save trace" in the viewer):

```json
{
  "format": "chassis-trace",
  "version": 1,
  "session": { ...TraceSession },
  "events": [ ...TraceEvent ]
}
```

**NDJSON stream** — one JSON object per line: the *header line* (the
document without `events`), then one event per line in `seq` order. This is
the form of files written incrementally (`TraceFileSink`) and of the live
protocol (`LiveSink` → viewer). Blank lines are ignored. A header line may
recur later in the stream — a resumed connection re-sends it — and readers
skip the repeats (the first header wins); `seq` stays strictly increasing
across the resume.

```
{"format":"chassis-trace","version":1,"session":{...}}
{"seq":1,"t":0,"kind":"viewModelCreated","vm":{"type":"TodoViewModel","id":1},...}
{"seq":2,"t":1830,"kind":"watchStarted","dispatchId":1,"vm":{...},...}
```

Conventional file extensions: `.chassis-trace.json` (document),
`.chassis-trace.ndjson` (stream). `TraceCodec.decode` reads both.

## Session

| field | type | meaning |
|---|---|---|
| `id` | string | unique id of the recording session |
| `startedAt` | ISO 8601 UTC | wall-clock instant of `t = 0` |
| `app`, `environment`, `device` | string? | human labels given by the app (`evolveme`, `preprod`, `Pixel 8 Pro · Android 15`) |
| `platform` | string? | `android`, `iOS`, `macOS`, `windows`, `linux`, `fuchsia`, `web` |
| `debug` | bool? | debug build |
| `recorder` | string? | producer, e.g. `chassis_telemetry 0.1.0` |
| `labels` | map<string,string>? | free-form (build number, git sha). Never user data. |
| `handlers` | `[{message, handler, kind}]` | the mediator's handler registry at `Chassis.initialize` — `kind` ∈ `command`, `read`, `watch`. Empty when the recorder was not installed through `initialize`. |

`staticMap` is an optional object containing the `chassis-map` document
for this build (see `chassis_builder/MAP_FORMAT.md`). It travels once in the
initialization header, is resent on reconnect, and remains in saved traces.
Readers without support ignore it; a newer map version must not prevent
reading runtime events. It is additive and does not change trace version 1.

## Events

Every event is an object with the **envelope** plus kind-specific fields,
flattened (no nested `payload`):

| field | type | meaning |
|---|---|---|
| `seq` | int | 1-based, dense, increasing — the event's identity within the session |
| `t` | int | microseconds since `session.startedAt`, monotone (Stopwatch, not wall clock) |
| `kind` | string | one of the kinds below |
| `dispatchId` | int? | the **flow** this event belongs to — present on every run/read/watch event |
| `vm` | `{type, id}`? | the owning ViewModel: runtime type + per-session instance number (first instance created is 1). Present on every ViewModel event; on flow events it is resolved from the flow's `dispatchRequested`/`watchStarted` |

Times are offsets, never wall clock: add `t` to `startedAt` to date an event.
Durations are derived, never stored: a run's duration is
`t(resultReceived) − t(dispatchSent)` of the same `dispatchId`.

### ViewModel lifecycle

| kind | fields | notes |
|---|---|---|
| `viewModelCreated` | `stateType`, `state: Value` | the initial state — the start of the ViewModel's state history |
| `viewModelDisposed` | — | after the `watchEnded(disposed)` of its active watches. Closes every flow still open on that ViewModel (e.g. a debounced run that never dispatched) |
| `stateChanged` | `stateType`, `next: Value` | one per `setState`. The previous state is the ViewModel's last `next` (or its `viewModelCreated.state`); it is not repeated |
| `eventSent` | `eventType`, `event: Value`, `buffered: bool` | `buffered`: emitted before the first `events` listener |

### run / read — one flow per `dispatchId`

```
dispatchRequested ─ policyOutcome ─┬─ (immediate|queued|debounced→) dispatchSent ─ resultReceived
                                   └─ dropped   (flow ends; winnerDispatchId names the run it rides)
```

| kind | fields | notes |
|---|---|---|
| `dispatchRequested` | `message: {type, params}`, `messageKind: command\|read`, `key`, `policy: {type, debounceMs?}`, `optimistic: bool` | mints the `dispatchId`. `key` is the run key (`toString()` of the key object, the message type by default) |
| `policyOutcome` | `decision: immediate\|debounced\|dropped\|queued`, `winnerDispatchId?` | how the `RunPolicy` arbitrated. A debounced request may never dispatch (a later request won the window, or the ViewModel was disposed) — the flow then has no further event |
| `dispatchSent` | `message`, `handler?` | the message crossed to the mediator — the real dispatch instant. `handler` comes from the session's registry |
| `resultReceived` | `result: AsyncValue`, `invalidation: none\|superseded\|disposed`, `wasOptimistic: bool` | `AsyncData` or `AsyncError`, never loading. `invalidation ≠ none` means the result arrived but was **not** reported to the callbacks. For an optimistic failure, `result.previous` is the rollback value |

### watch — one flow per subscription

| kind | fields | notes |
|---|---|---|
| `watchStarted` | `query: {type, params}`, `key`, `replacedPrevious: bool`, `handler?` | mints the `dispatchId`. `replacedPrevious`: an active watch on the same key was cancelled (it gets its own `watchEnded(replaced)`) |
| `watchEmission` | `state: AsyncValue` | `AsyncData` (emission) or `AsyncError` (soft error, last data in `previous`) |
| `watchEnded` | `reason: done\|cancelled\|replaced\|disposed\|failedToStart` | exactly one per watch. `failedToStart` comes right after `watchStarted`: the watch was never live |

### custom

| kind | fields | notes |
|---|---|---|
| `custom` | `name`, `data: Fields` | `Telemetry.log(name, data:)` — infrastructure signals (`session.expired`), system events (connectivity, lifecycle), business annotations. No `vm`, no `dispatchId` |

### uncaught errors — outside any flow

| kind | fields | notes |
|---|---|---|
| `uncaughtError` | `source: framework\|isolate\|manual`, `error: Value`, `stackTrace: string?`, `fatal: bool`, `library?`, `context?`, `coalesced: int` | an error nobody caught, recorded by default (`TelemetryRecorder(captureUncaughtErrors: false)` opts out) or handed over by the app (`Telemetry.error`). `framework`: reported through `FlutterError.onError` — a build, layout, paint, or gesture callback threw; `library` and `context` are the framework's words (`widgets library`, `building TodoList`). `isolate`: left unhandled in the root isolate (`PlatformDispatcher.onError`) — an unawaited future failed. `manual`: given by the app. `fatal` follows Dart's distinction: an `Error` is a bug, an `Exception` an expected failure. `coalesced`: identical errors (same source, type, message, context) dropped since the previous recorded one because they came within the recorder's repeat window (1 s by default) — a widget that throws on every frame records once a second. No `vm`, no `dispatchId`: `t` places it among the flows it interrupted |

## Values

Payloads (`state`, `next`, `event`, `params`, `result`, `data`, `error`) are encoded
by `ValueEncoder`: best-effort, reflection-free, bounded, redacted. The
shape is recursive:

- `null`, booleans, finite numbers, strings → as-is (strings truncated with
  a trailing `…`; `NaN`/`Infinity` → `{"$type": "double", "$repr": "NaN"}`);
- lists, sets, iterables → JSON arrays; a capped collection ends with
  `{"$truncated": "items", "omitted": n}` (`omitted` is absent for lazy
  iterables, whose total length is unknown without traversing them);
- objects → `{"$type": "<runtime type>", ...fields}` where:
  - `Command`/`Query` spread their `params`;
  - an object with `toJson()` spreads the returned map (`{"$type", "$value":
    ...}` when `toJson` returns a non-map);
  - `Async<T>` → `AsyncData<T>{value}`, `AsyncLoading<T>{previous}`,
    `AsyncError<T>{error, stackTrace, previous}` — `previous` is an
    `AsyncData` value or null;
  - enums → `{"$type": "Color", "$repr": "red"}`; `DateTime` (ISO 8601),
    `Duration`, `Uri` → `{"$type", "$repr"}`;
  - maps → `{"$type": "Map", ...entries}` when all keys are strings, else
    `{"$type": "Map", "$entries": [[key, value], ...]}`;
  - anything else → `{"$type": "<runtime type>", "$repr": toString()}`;
- beyond the depth cap → `{"$type": ..., "$truncated": "depth"}`;
- the value of a key named like a secret (`password`, `token`,
  `accessToken`, `authorization`, `apiKey`, ... — see
  `defaultRedactedKeys`) → `{"$redacted": true}`, before it reaches any sink.

Caps default to depth 8, 200 items per collection, 2 000 characters per
string, 4 000 per stack trace (`ValueEncoder` parameters).

`$type` is the Dart `runtimeType` name; generic arguments are kept
(`AsyncData<Meal>`, `List<JournalEntry>` is *not* kept for arrays — arrays
are bare). Private implementation names lose their underscore (`Map`, not
`_Map<String, int>`).

## Reading a trace

- **Flows**: group events by `dispatchId`; the first event of a flow is its
  `dispatchRequested` or `watchStarted`, which also carries the `vm`.
- **Tracks**: group by `vm` — one timeline track per ViewModel instance.
- **Spans**: a run spans `dispatchSent → resultReceived`; a watch spans
  `watchStarted → watchEnded`; a policy wait spans `dispatchRequested →
  dispatchSent` (debounced/queued).
- **State history**: per `vm`, `viewModelCreated.state` then every
  `stateChanged.next`, in `seq` order; a diff is between consecutive entries.
- **Causality**: `resultReceived`/`watchEmission` (the framework reports)
  precedes the `stateChanged` the callback performs (the user applies) —
  both levels are recorded on purpose; the viewer relates them by order on
  the same `vm`.
- **Errors**: a `resultReceived`/`watchEmission` carrying an `AsyncError`
  is a flow's failure — its chain says how it got there; an `uncaughtError`
  belongs to no flow — the events just before it are its context.
- **Handlers**: `session.handlers` maps message type → handler type; the
  static map (`chassis_builder`'s `map.json`) adds ports, implementations,
  features, and edge provenance.
