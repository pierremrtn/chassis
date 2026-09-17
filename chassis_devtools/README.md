# chassis_devtools

[![pub package](https://img.shields.io/pub/v/chassis_devtools.svg)](https://pub.dev/packages/chassis_devtools)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

Development tooling for **[chassis_telemetry](https://pub.dev/packages/chassis_telemetry)**: the viewer, and the sinks that feed it.

* **`dart run chassis_devtools:viewer`** — serves the chassis viewer on `http://127.0.0.1:9137`: a live map of the app, a scrubbable timeline, and a typed event inspector. It accepts running apps over WebSocket, records every live session under `~/.chassis/traces` — the flight recorder behind the viewer: the trace of a bug you did not plan to record is still there — keeping the newest 30, under 200 MB, for 30 days (`--max-recordings`, `--max-size`, `--no-persist`; a session that ends without an event is not kept), and opens trace files given as arguments or dropped on the home screen. Recordings can be deleted from the home screen, one by one or all at once.
* **`dart run chassis_devtools:query`** — the same answers in the terminal, for humans and coding agents: session digest, events after a cursor, the causal chain of a dispatch, a ViewModel's state and its diff, errors, the architecture map. Compact text by default, `--format json` on request; talks to the running viewer, or reads a trace file with `--file`.
* **`LiveSink`** — streams the running app to the viewer (the app connects; buffered and auto-reconnecting while the viewer is down).
* **`TraceFileSink`** — writes the session to an NDJSON file as it happens.

## Wire it

```dart
void main() {
  final recorder = TelemetryRecorder(
    sinks: [
      MemorySink(),
      if (kDebugMode) LiveSink.localhost(), // ws://127.0.0.1:9137/ws/app
    ],
    app: 'evolveme',
    environment: 'debug',
  );
  Chassis.initialize(AppMediator(...), telemetry: recorder);
  runApp(const MyApp());
}
```

Then, in a terminal at the app's root:

```
dart run chassis_devtools:viewer
```

Physical Android device: the viewer runs `adb reverse tcp:9137 tcp:9137` for every connected device at startup (when `adb` is on PATH), so `LiveSink.localhost()` works unchanged — plug the device in before starting the viewer, or run the command yourself. Android emulator: the host is `10.0.2.2`. Otherwise start the viewer with `--host 0.0.0.0` and point `LiveSink` at your machine's LAN address.

## CLI

```
dart run chassis_devtools:viewer [options] [trace files...]
  -p, --port        Port to listen on (default 9137)
      --host        Address to bind (default 127.0.0.1)
      --traces-dir  Where live sessions are recorded and listed from (default ~/.chassis/traces)
      --max-recordings  How many recordings to keep, newest first (default 30; 0: no bound)
      --max-size    Total size of the recordings kept, in MB (default 200; 0: no bound)
      --map         A static map.json (from chassis_builder) to serve
      --[no-]persist  Record live sessions to disk (default on)
      --[no-]open     Open the viewer in the browser (default on)
      --[no-]adb-reverse  adb reverse the port on connected Android devices (default on)
```

### Query

```
dart run chassis_devtools:query [options] <command> [command options]
      --server=<URL>    Viewer server (default http://127.0.0.1:9137, or $CHASSIS_VIEWER_URL)
      --file=<PATH>     Read a trace file instead of talking to a server
      --session=<ID>    Session to query (default: the single connected live session, else the most recent)
      --format          text (default) | json
      --map=<PATH>      chassis_map.json (default ./chassis_map.json, else the server's)

  sessions                                   live and recorded sessions
  overview                                   session digest
  events   [--after-seq N] [--kind k,k] [--vm Type[#id]] [--dispatch ID]
           [--since 30s | --from T --to T] [--limit N]      (default limit 200)
           [--follow [--idle 3s] [--timeout 60s]]          (live: returns once the app is idle)
  dispatch <dispatchId>                      causal chain: steps, timings, params, result, effects
  state    <vm> [--at-seq N | --at T] [--diff]
  errors   [--after-seq N]
  map      [--kind vm|message|handler|port|impl] [--grep TEXT]
  describe <name|id>                         one node: kind, source file:line, edges, registry entry
  export   [--out PATH] [--after-seq N] [--from T --to T]   writes a .chassis-trace.json
  mark     <label>                           prints a cursor {seq, t} on the live session
```

Every event line starts with its `seq`, the cursor: `events --after-seq N` continues from it, `mark` records one before a manipulation, `--follow` waits for the manipulation's events. Exit codes: 0 ok · 1 usage · 2 no server · 3 unknown or ambiguous session · 4 unreadable file. `--file` covers everything but `sessions`, `mark`, and `--follow`; `map` and `describe` work from `chassis_map.json` alone.

```
$ dart run chassis_devtools:query mark start
mark #212 +01:04.318 start
$ dart run chassis_devtools:query events --after-seq 212 --follow
#213    +01:06.002   dispatchRequested  ToggleTodoCommand                                 TodoViewModel#1  flow #9
#214    +01:06.002   policyOutcome      ToggleTodoCommand · immediate                     TodoViewModel#1  flow #9
#215    +01:06.003   dispatchSent       ToggleTodoCommand · → ToggleTodoHandler           TodoViewModel#1  flow #9
#216    +01:06.004   resultReceived     ToggleTodoCommand · AsyncData<void>               TodoViewModel#1  flow #9
$ dart run chassis_devtools:query dispatch 9
flow #9 · command · ToggleTodoCommand · TodoViewModel#1 · → ToggleTodoHandler · done
...
```

## Protocol

Apps speak NDJSON on `/ws/app` — the trace's header line, then one event per frame (`chassis_telemetry/TRACE_FORMAT.md`). The server resumes a session by id when the app reconnects.

Browsers use REST (`GET /api/sessions`, `GET /api/sessions/:id`, `GET /api/map`, `GET /api/health`) and JSON messages on `/ws/viewer`; the query CLI (and any other client) uses the **session query routes** below.

| direction | message |
|---|---|
| server → viewer | `{"type":"hello","protocol":1}` on connect |
| viewer → server | `{"type":"subscribe","sessionId","afterSeq"}` — then the server sends `{"type":"session","sessionId","live","header","eventCount"}` and `{"type":"events","sessionId","events":[...]}` batches (backlog after `afterSeq`, then live) |
| viewer → server | `{"type":"unsubscribe","sessionId"}`, `{"type":"ping"}` → `{"type":"pong"}` |
| server → all viewers | `{"type":"session-started","session"}`, `{"type":"session-ended","sessionId"}`, `{"type":"sessions"}` (the list changed — refetch) |

Session query routes — JSON by default, compact text with `Accept: text/plain` (or `?format=text`); `:id` is a live session id or a `file:<name>` id from `/api/sessions`:

| route | answers |
|---|---|
| `GET /api/sessions/:id/overview` | the session digest: ViewModels, messages with counts and median durations, policy outcomes, errors |
| `GET /api/sessions/:id/events?afterSeq=&kind=a,b&vm=Type[#id]&dispatchId=&from=&to=&limit=` | events after the cursor, filtered; `hasMore` + `nextAfterSeq` to continue. `&follow=1&idle=<ms>&timeout=<ms>` long-polls a live session: the response comes once `idle` ms passed without a new event (after at least one past the cursor), at `timeout`, or when the app disconnects |
| `GET /api/sessions/:id/dispatches/:dispatchId` | the causal chain of one flow: steps with the time between them, params, result or last emission, the state changes and events it caused |
| `GET /api/sessions/:id/state?vm=Type[#id]&seq=\|t=&diff=1` | the ViewModel's state at that instant (default: now), with the previous snapshot and the diff |
| `GET /api/sessions/:id/errors?afterSeq=` | every `AsyncError` result or emission, each with its chain, and every `uncaughtError` with its source |
| `POST /api/sessions/:id/marks` `{"label"}` · `GET …/marks` | places / lists marks — cursors `{seq, t, label, at}` stored next to the recording (`<trace>.marks.json`), never in the trace |

This package is part of the Chassis framework — start with the **[chassis package](https://pub.dev/packages/chassis)** or the **[documentation](https://pierremrtn.github.io/chassis/)**.

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
