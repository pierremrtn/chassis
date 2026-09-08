# Telemetry & the viewer

> *In racing, the chassis is what makes the car predictable. Telemetry is what lets the engineers see it.*

Chassis applications can be watched thinking. Because every intent crosses one boundary — a typed message through the mediator — and because the framework owns the ViewModel, the runtime can be observed without instrumenting your code: every dispatch, policy decision, result, watch emission, state change, and one-time event is recorded as a typed, versioned **trace**. The **chassis viewer** renders that trace as a live **map** of the architecture, a scrubbable **timeline**, and an **event inspector** — and the same trace is a complete, unambiguous bug report a coding agent can read.

Three packages, by where they run:

| package | runs | role |
|---|---|---|
| [`chassis_telemetry`](https://pub.dev/packages/chassis_telemetry) | in the app | `TelemetryRecorder` (the `ChassisTelemetry` implementation), sinks, `Telemetry.log`, the trace format |
| [`chassis_devtools`](https://pub.dev/packages/chassis_devtools) | on your machine | `LiveSink` (app → viewer), `TraceFileSink`, `dart run chassis_devtools:viewer` |
| [`chassis_builder`](https://pub.dev/packages/chassis_builder) (`chassis_map`, opt-in) | at build time | the static map the viewer overlays the trace on |

## Record

```dart
void main() {
  final telemetry = TelemetryRecorder(
    sinks: [
      MemorySink(), // a ring buffer of the last 10 000 events
      if (kDebugMode) LiveSink.localhost(), // stream to the viewer
    ],
    app: 'evolveme',
    environment: kDebugMode ? 'debug' : 'release',
  );
  Chassis.initialize(
    AppMediator(journalRepository: DriftJournalRepository()),
    telemetry: telemetry,
  );
  runApp(const EvolveMeApp());
}
```

Nothing else changes. ViewModels, handlers, and widgets are observed by `chassis_flutter` itself; without a `telemetry:` argument the hooks cost nothing.

Custom events — the infrastructure signal that explains everything downstream, a connectivity change, a business annotation — go through the ambient facade:

```dart
Telemetry.log('session.expired', data: {'status': 401});
```

**What a trace holds.** Each event carries an envelope (`seq`, `t` in microseconds since the session started, `kind`, the owning ViewModel, the `dispatchId` of its flow) and a typed payload: `viewModelCreated` / `viewModelDisposed`, `stateChanged`, `eventSent`, the run/read flow — `dispatchRequested` → `policyOutcome` (`immediate`, `debounced`, `dropped`, `queued`) → `dispatchSent` → `resultReceived` (with `invalidation`: `none`, `superseded`, `disposed`) — and the watch lifecycle — `watchStarted` → `watchEmission` → `watchEnded` (`done`, `cancelled`, `replaced`, `disposed`, `failedToStart`). The session header carries the mediator's handler registry, so the viewer names the handler behind each dispatch. The contract is [`TRACE_FORMAT.md`](https://github.com/pierremrtn/chassis/blob/main/chassis_telemetry/TRACE_FORMAT.md) and its JSON Schema.

**Payloads.** States, events, params, and results are encoded best-effort: objects exposing `toJson()` are spread under their type name; `Async<T>` keeps its shape; collections, strings, and depth are capped; the values of keys named like secrets (`password`, `token`, `accessToken`, `authorization`, ...) are redacted before they reach any sink. An object without `toJson()` shows as its `toString()` — give your state classes a `toJson()` and the viewer shows their fields.

## Watch

```bash
dart run chassis_devtools:viewer
```

opens the viewer on `http://127.0.0.1:9137`. Run the app: it connects, and its session appears as **LIVE** — the map lights up as dispatches travel from ViewModel to handler, the timeline draws one track per ViewModel instance (spans for runs, bars for watches, ticks for state changes, badges for `dropped` / `debounced ×3` / `superseded`), the event log streams. Select anything — an event, a span, a node — and the inspector shows its payload as a tree, the **causal chain** of its flow (`requested → immediate → sent → result · 230 ms`), and for a `stateChanged` the **diff** between the previous and next state.

Live sessions are recorded under `~/.chassis/traces` (30 days), listed on the home screen, and reopenable later as **RECORDED**; **Save trace** downloads the session as a `.chassis-trace.json` file — drop one on the viewer to open it, or hand it to a coding agent.

Physical Android device: the viewer runs `adb reverse tcp:9137 tcp:9137` on every connected device at startup (`adb` on PATH), so `LiveSink.localhost()` works unchanged — plug the device in first, or run the command yourself. Android emulator: the host is `10.0.2.2` (`LiveSink(Uri.parse('ws://10.0.2.2:9137/ws/app'))`). Otherwise start the viewer with `--host 0.0.0.0` and use your machine's LAN address.

## The map

Without anything else, the map shows what the session revealed: ViewModels, the messages they dispatched, the handlers that served them. Enable the static map to see the **whole** application — including what never ran:

```yaml
# build.yaml
targets:
  $default:
    builders:
      chassis_builder:chassis_map:
        enabled: true
```

`dart run build_runner build` writes `chassis_map.json` at the package root (commit it; it is deterministic). The viewer, started from that directory, picks it up and draws the five layers — ViewModels → messages → handlers → repository ports → implementations — with each edge's **provenance**: `inferred` (in the code, dashed), `confirmed` (in the code and observed, solid), `runtime-only` (observed, not in the code — a blind spot of the static analysis, in a distinct color). An inferred edge that never gets confirmed is a dead-code candidate. Format: [`MAP_FORMAT.md`](https://github.com/pierremrtn/chassis/blob/main/chassis_builder/MAP_FORMAT.md).

## Privacy

Payloads *are* the business data. Redaction by key name is on by default and configurable (`ValueEncoder(redactedKeys: ...)`); the encoder never retains the objects it sees; the live socket is loopback-only unless you bind otherwise; nothing leaves your machine. The framework rule "never put secrets in `params`" is tooling now, not just a guideline.

## Beyond

The trace is the primitive; everything else is a reader. What ships today covers development: live and recorded sessions on your desk. Generated serialization (readable payloads without `toJson()`, `@redacted` fields), an on-device flight recorder with error-report capture, and deterministic replay build on the same format — the viewer already has the vocabulary for them.
