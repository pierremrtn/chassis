# chassis_devtools

[![pub package](https://img.shields.io/pub/v/chassis_devtools.svg)](https://pub.dev/packages/chassis_devtools)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

Development tooling for **[chassis_telemetry](https://pub.dev/packages/chassis_telemetry)**: the viewer, and the sinks that feed it.

* **`dart run chassis_devtools:viewer`** — serves the chassis viewer on `http://127.0.0.1:9137`: a live map of the app, a scrubbable timeline, and a typed event inspector. It accepts running apps over WebSocket, records every live session under `~/.chassis/traces` (30-day retention), and opens trace files given as arguments or dropped on the home screen.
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
      --map         A static map.json (from chassis_builder) to serve
      --[no-]persist  Record live sessions to disk (default on)
      --[no-]open     Open the viewer in the browser (default on)
      --[no-]adb-reverse  adb reverse the port on connected Android devices (default on)
```

## Protocol

Apps speak NDJSON on `/ws/app` — the trace's header line, then one event per frame (`chassis_telemetry/TRACE_FORMAT.md`). The server resumes a session by id when the app reconnects.

Browsers use REST (`GET /api/sessions`, `GET /api/sessions/:id`, `GET /api/map`, `GET /api/health`) and JSON messages on `/ws/viewer`:

| direction | message |
|---|---|
| server → viewer | `{"type":"hello","protocol":1}` on connect |
| viewer → server | `{"type":"subscribe","sessionId","afterSeq"}` — then the server sends `{"type":"session","sessionId","live","header","eventCount"}` and `{"type":"events","sessionId","events":[...]}` batches (backlog after `afterSeq`, then live) |
| viewer → server | `{"type":"unsubscribe","sessionId"}`, `{"type":"ping"}` → `{"type":"pong"}` |
| server → all viewers | `{"type":"session-started","session"}`, `{"type":"session-ended","sessionId"}`, `{"type":"sessions"}` (the list changed — refetch) |

This package is part of the Chassis framework — start with the **[chassis package](https://pub.dev/packages/chassis)** or the **[documentation](https://pierremrtn.github.io/chassis/)**.

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
