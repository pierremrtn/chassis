# Telemetry & the viewer

> *In racing, the chassis is what makes the car predictable. Telemetry is what lets the engineers see it.*

Chassis applications can be watched thinking. Because every intent crosses one boundary — a typed message through the mediator — and because the framework owns the ViewModel, the runtime can be observed without instrumenting your code: every dispatch, policy decision, result, watch emission, state change, and one-time event is recorded as a typed, versioned **trace**. The **chassis viewer** renders that trace as a live **map** of the architecture, a scrubbable **timeline**, and an **event inspector** — and the same trace is a complete, unambiguous bug report a coding agent can read.

Three packages, by where they run:

| package | runs | role |
|---|---|---|
| [`chassis_telemetry`](https://pub.dev/packages/chassis_telemetry) | in the app | `TelemetryRecorder` (the `ChassisTelemetry` implementation), sinks, `Telemetry.log`, the trace format |
| [`chassis_devtools`](https://pub.dev/packages/chassis_devtools) | on your machine | `LiveSink` (app → viewer), `TraceFileSink`, `dart run chassis_devtools:viewer`, `dart run chassis_devtools:query` |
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

**Uncaught errors.** The errors nobody caught land in the trace too, next to the flows they interrupted: what the framework reports through `FlutterError.onError` — a widget's `build`, a layout, a gesture callback that threw — and what is left unhandled in the root isolate through `PlatformDispatcher.onError` — an unawaited future. The recorder chains onto the handlers already in place and calls them afterwards, so the red screen, the console, Sentry or Crashlytics keep working: nothing is swallowed (`captureUncaughtErrors: false` leaves the handlers alone). Identical errors within a second are coalesced into a count — a widget that throws on every frame does not flood the trace. An error the app catches itself goes through the same door:

```dart
runZonedGuarded(() => runApp(const EvolveMeApp()), Telemetry.error);
```

**What a trace holds.** Each event carries an envelope (`seq`, `t` in microseconds since the session started, `kind`, the owning ViewModel, the `dispatchId` of its flow) and a typed payload: `viewModelCreated` / `viewModelDisposed`, `stateChanged`, `eventSent`, the run/read flow — `dispatchRequested` → `policyOutcome` (`immediate`, `debounced`, `dropped`, `queued`) → `dispatchSent` → `resultReceived` (with `invalidation`: `none`, `superseded`, `disposed`) — and the watch lifecycle — `watchStarted` → `watchEmission` → `watchEnded` (`done`, `cancelled`, `replaced`, `disposed`, `failedToStart`) — and, outside any flow, `custom` events and `uncaughtError` (its `source`: `framework`, `isolate`, or `manual`; `fatal`; where the framework caught it). The session header carries the mediator's handler registry, so the viewer names the handler behind each dispatch. The contract is [`TRACE_FORMAT.md`](https://github.com/pierremrtn/chassis/blob/main/chassis_telemetry/TRACE_FORMAT.md) and its JSON Schema.

**Payloads.** States, events, params, and results are encoded best-effort: objects exposing `toJson()` are spread under their type name; `Async<T>` keeps its shape; collections, strings, and depth are capped; the values of keys named like secrets (`password`, `token`, `accessToken`, `authorization`, ...) are redacted before they reach any sink. An object without `toJson()` shows as its `toString()` — give your state classes a `toJson()` and the viewer shows their fields.

## Watch

```bash
dart run chassis_devtools:viewer
```

opens the viewer on `http://127.0.0.1:9137`. Run the app: it connects, and its session appears as **LIVE** — the map lights up as dispatches travel from ViewModel to handler, the timeline draws one track per ViewModel instance (spans for runs, bars for watches — one lane per concurrent one —, dots for state changes and sent events, badges for `dropped` / `debounced ×3` / `superseded`; everything drawn is clickable) and, above them, a row for the uncaught errors — a red dot each, ringed when the framework reported it —, the event log streams. The timeline sits at the bottom, with a strip that always shows the whole session — event density, errors, the playhead — and, opened, the detail per ViewModel with a draggable window over that strip. Its playhead is the time control, scrubbed by hand or played back at real time (space; ¼× to 8×): the map shows the app at that instant (**All** of the architecture, what the session had **Used** by then, or only the ViewModels **Active** at that moment), and the log dims what has not happened yet. Select anything — an event, a span, a node — and the inspector shows its payload as a tree, the **causal chain** of its flow (`requested → immediate → sent → result · 230 ms`), and for a `stateChanged` the **diff** between the previous and next state.

The server writes every live session under `~/.chassis/traces` as it happens — the flight recorder behind the viewer, so the trace of a bug you did not plan to record is still there: sessions are listed on the home screen, reopenable later as **RECORDED**, and deletable there one by one or all at once. It keeps the newest 30, under 200 MB, for 30 days (`--max-recordings`, `--max-size`, or `--no-persist`); a session that ends without an event is not kept. In the viewer, events flow into the view as they happen; **Record** starts a trace at that moment — the view restarts on what is alive (the instances, their state, the open flows) and its clock on the next event, everything before is left out —, **Stop** completes it (what comes after is left out too), and **Save trace** downloads it as a `.chassis-trace.json` file — drop one on the viewer to open it, or hand it to a coding agent. **Clear** restarts the view the same way, without recording.

Physical Android device: the viewer runs `adb reverse tcp:9137 tcp:9137` on every connected device at startup (`adb` on PATH), so `LiveSink.localhost()` works unchanged — plug the device in first, or run the command yourself. Android emulator: the host is `10.0.2.2` (`LiveSink(Uri.parse('ws://10.0.2.2:9137/ws/app'))`). Otherwise start the viewer with `--host 0.0.0.0` and use your machine's LAN address.

## Ask

The viewer is for eyes. The same questions have a terminal form, for a human at a shell and for a coding agent debugging the app:

```bash
dart run chassis_devtools:query overview
```

```
session hm3pnl3tnr-4ev2zo · todo · debug (iOS, debug)
started 2026-09-08T13:36:59.551248Z · duration 2 min · 32 events · last seq 32
recorder chassis_telemetry 0.1.0

ViewModels (1, 1 alive)
  TodoViewModel#1           alive · created +00:00.185 · 7 states · 5 dispatches · 1 watch · 1 dropped

Messages (3)
  AddTodoCommand            command · → AddTodoHandler · 1 dispatch · median 3.3 ms
  ToggleTodoCommand         command · → ToggleTodoHandler · 4 dispatches · 1 dropped · median 1.5 s
  WatchTodosQuery           watch · → WatchTodosHandler · 1 watch

Policy outcomes: immediate 4 · dropped 1
Errors: 0 · Custom events: 0 · Open flows: 1
```

The CLI talks to the running viewer (`dart run chassis_devtools:viewer`, from the app's directory so it finds `chassis_map.json`) and picks the connected app by default; `--file some.chassis-trace.json` reads a recording instead, with no server at all. Every event line starts with its `seq`, and `seq` is the cursor of the whole channel:

```bash
dart run chassis_devtools:query mark start                  # → mark #32 +03:51.933 start
# reproduce the bug in the app…
dart run chassis_devtools:query events --after-seq 32 --follow   # returns once the app is idle
dart run chassis_devtools:query dispatch 8                  # the chain of the suspicious flow
dart run chassis_devtools:query state TodoViewModel --at-seq 40 --diff
dart run chassis_devtools:query errors --after-seq 32
dart run chassis_devtools:query describe ToggleTodoHandler  # → lib/application/todo_handlers.dart:38
```

```
$ dart run chassis_devtools:query events --after-seq 32 --follow
#33     +04:06.958   dispatchRequested  ToggleTodoCommand · droppable                     TodoViewModel#1  flow #7
#34     +04:06.958   policyOutcome      ToggleTodoCommand · immediate                     TodoViewModel#1  flow #7
#35     +04:06.959   dispatchSent       ToggleTodoCommand · → ToggleTodoHandler           TodoViewModel#1  flow #7
#36     +04:08.559   dispatchRequested  ToggleTodoCommand · droppable                     TodoViewModel#1  flow #8
#37     +04:08.559   policyOutcome      ToggleTodoCommand · dropped · winner #7           TodoViewModel#1  flow #8
#38     +04:10.961   resultReceived     ToggleTodoCommand · AsyncData<void>               TodoViewModel#1  flow #7
#39     +04:10.961   watchEmission      WatchTodosQuery · 1 item                          TodoViewModel#1  flow #1
#40     +04:10.961   stateChanged       TodoState · 1 field changed                       TodoViewModel#1

$ dart run chassis_devtools:query dispatch 8
flow #8 · command · ToggleTodoCommand · TodoViewModel#1 · → ToggleTodoHandler · dropped · policy droppable
params
  id: '0'
chain
  #36   +04:08.559            dispatchRequested #8 · TodoViewModel · ToggleTodoCommand
  #37   +04:08.559 +648 µs    policyOutcome dropped · run #7 in flight — takes its result
  total 648 µs
```

`dispatch` shows the flow's steps with the time between them, its params, its result, and the state changes and events it caused; `state` shows the ViewModel's state at that instant and what changed since the previous one (`~ todos.value.0.isCompleted: true → false`); `errors` lists every `AsyncError` with its chain, and every uncaught error with its source, context, and the head of its stack; `describe` and `map` go from a name to a `file:line` and to the edges around it, with their provenance. Output is compact text by default — sized for a context window — and `--format json` for programs. The full command list is in the [`chassis_devtools` README](https://pub.dev/packages/chassis_devtools).

The `chassis-debug-live` skill (installed with `dart run chassis:install_skills`) teaches a coding agent the workflow: mark, reproduce, follow, read the chain, locate the source, write the failing test first, fix, verify at runtime. The transcript above comes from that workflow run end to end on the todo example: a `droppable` toggle over a slow backend, the symptom "toggling a todo sometimes does nothing" as the only prompt. The agent read the cause off the trace — the second tap is a request without a dispatch, `dropped · winner #7` — before opening a source file, wrote the ViewModel test that reproduces the two taps through `TestMediator` (it failed under `droppable`), switched the policy to `sequential`, hot reloaded, and confirmed with a new mark that both taps now run (`queued`, two state changes, no errors).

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

`dart run build_runner build` writes `chassis_map.json` at the package root (commit it; it is deterministic). The viewer, started from that directory, picks it up and draws the whole architecture — ViewModels → messages → handlers → dependencies (a repository port is folded into its implementation; it stays visible only when no implementation is known). Dispatch and handler edges carry their **provenance**: declared in the code but not observed yet (dashed), observed (solid), observed but not declared — a blind spot of the static analysis, in a distinct color. A declared edge that is never observed is a dead-code candidate; dependency edges come from the code alone and are drawn plain. Format: [`MAP_FORMAT.md`](https://github.com/pierremrtn/chassis/blob/main/chassis_builder/MAP_FORMAT.md).

## Privacy

Payloads *are* the business data. Redaction by key name is on by default and configurable (`ValueEncoder(redactedKeys: ...)`); the encoder never retains the objects it sees; the live socket is loopback-only unless you bind otherwise; nothing leaves your machine. The framework rule "never put secrets in `params`" is tooling now, not just a guideline.

## Beyond

The trace is the primitive; everything else is a reader. What ships today covers development: live and recorded sessions on your desk. Generated serialization (readable payloads without `toJson()`, `@redacted` fields), an on-device flight recorder with error-report capture, and deterministic replay build on the same format — the viewer already has the vocabulary for them.
