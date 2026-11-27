# chassis_devtools

[![pub package](https://img.shields.io/pub/v/chassis_devtools.svg)](https://pub.dev/packages/chassis_devtools)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

Debugging tools for Chassis apps: a **viewer for developers**, a **query CLI for coding agents**, and the sinks that stream or save traces from [chassis_telemetry](https://pub.dev/packages/chassis_telemetry).

![Chassis viewer showing errors, timeline tracks, and a selected query failure](https://raw.githubusercontent.com/pierremrtn/chassis/main/docs/assets/viewer/debug-errors.jpg)

*Current viewer, bundled sample trace opened as a recorded session.*

[Setup and viewer guide](https://pierremrtn.github.io/chassis/07_telemetry/) · [Agent debugging workflow](https://pierremrtn.github.io/chassis/08_agent_debugging/)

* **`dart run chassis_devtools:viewer`** — serves the chassis viewer on `http://127.0.0.1:9137`: a live map of the app, a scrubbable timeline, and a typed event inspector. It accepts running apps over WebSocket, records every live session under `~/.chassis/traces` — the flight recorder behind the viewer: the trace of a bug you did not plan to record is still there — keeping the newest 30, under 200 MB, for 30 days (`--max-recordings`, `--max-size`, `--no-persist`; a session that ends without an event is not kept), and opens trace files given as arguments or dropped on the home screen. Recordings can be deleted from the home screen, one by one or all at once.
* **`dart run chassis_devtools:query`** — the same answers in the terminal, for humans and coding agents: session digest, events after a cursor, the causal chain of a dispatch, a ViewModel's state and its diff, errors, the architecture map. Compact text by default, `--format json` on request; talks to the running viewer, or reads a trace file with `--file`.
* **`LiveSink`** — streams the running app to the viewer (the app connects; buffered and auto-reconnecting while the viewer is down).
* **`TraceFileSink`** — writes the session to an NDJSON file as it happens.

## Install and connect

Install the desktop tool once with **Dart 3.13+**, then launch it from any
directory. Flutter and Node.js are not required to install or run the tool;
the published package embeds its web UI in the native executable.

```bash
dart install chassis_devtools
chassis-devtools
chassis-devtools query overview
chassis-devtools replay bug.chassis-trace.json
```

If the command is not found, follow the PATH instruction printed by
`dart install`. `chassis-devtools viewer --help` lists the server options;
without a subcommand, `chassis-devtools` starts that viewer. The original
`dart run chassis_devtools:viewer`, `:query`, and `:replay` entry points remain
available inside an app's dependencies.

To connect a Flutter app, add these dependencies in the app:

```bash
flutter pub add chassis_telemetry chassis_devtools
```

These are regular dependencies when imported by your app. Wire telemetry at
the composition root; keep your app imports and mediator's repository arguments:

```dart
import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

void main() {
  Chassis.initialize(
    AppMediator(),
    telemetry: kDebugMode
        ? TelemetryRecorder(
            sinks: [MemorySink(), LiveSink.localhost()],
            app: 'my_app',
            environment: 'debug',
          )
        : null,
  );
  runApp(const MyApp());
}
```

Keep the viewer running in a terminal. Apps can send their own architecture
map in the initialization header (see below); the app root is needed only
for automatic discovery of an older app’s `chassis_map.json`:

```bash
dart run chassis_devtools:viewer
```

Launch the app, then open its card under **Live sessions** at [http://127.0.0.1:9137](http://127.0.0.1:9137).
Use `--no-open` when only the CLI needs the server. To try the UI without a
device, click **Open the sample trace** on the home screen. In a source
checkout, use the [development workflow](../viewer/README.md#develop):
Vite and the Dart server run from source, with no executable compilation.

For a USB Android device, the viewer runs `adb reverse tcp:9137 tcp:9137`
on devices connected at startup when `adb` is on PATH. For an Android emulator,
use `LiveSink(Uri.parse('ws://10.0.2.2:9137/ws/app'))`. Other devices can use the
host's LAN address with `viewer --host 0.0.0.0` on a trusted development network.
The [connection guide](https://pierremrtn.github.io/chassis/07_telemetry/#connect-a-device)
covers these options.

## First investigation

With the app and server running, in a second terminal:

```bash
dart run chassis_devtools:query overview
dart run chassis_devtools:query mark before-action
# Reproduce the symptom; replace 32 with the seq returned by the mark.
dart run chassis_devtools:query events --after-seq 32 --follow --timeout 30s
dart run chassis_devtools:query errors --after-seq 32
```

Read the suspicious flow with `dispatch ID`, inspect its state with
`state ViewModelName --diff`, and locate its code with `describe HandlerName`.
Use a flow's `dispatchId` for `dispatch`; use an event's `seq` for cursor and
state filters. The [agent guide](https://pierremrtn.github.io/chassis/08_agent_debugging/)
includes a reproducible sample, regression-test workflow, and troubleshooting.

## Save and inspect a recording

The server records full live sessions independently of the viewer's
**Record → Stop → Save trace** controls, which capture a focused reproduction.
Reopen recordings from the home screen, drop a trace file into the viewer,
or inspect it without a server:

```bash
dart run chassis_devtools:query export --out bug.chassis-trace.json
dart run chassis_devtools:query --file bug.chassis-trace.json overview
dart run chassis_devtools:query --file bug.chassis-trace.json errors
dart run chassis_devtools:viewer bug.chassis-trace.json
```

Both JSON and NDJSON traces are accepted. For direct recording to an app-side
file, use `TraceFileSink.path(...)` on platforms with `dart:io`; Flutter web
uses `LiveSink` instead.

## CLI

```
dart run chassis_devtools:viewer [options] [trace files...]
  -p, --port        Port to listen on (default 9137)
      --host        Address to bind (default 127.0.0.1)
      --traces-dir  Where live sessions are recorded and listed from (default ~/.chassis/traces)
      --max-recordings  How many recordings to keep, newest first (default 30; 0: no bound)
      --max-size    Total size of the recordings kept, in MB (default 200; 0: no bound)
      --map         A chassis_map.json (from chassis_builder) to serve
      --ui-dir      Serve a custom viewer build directory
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

### Scripted queries and exit codes

Put global options (`--file`, `--session`, `--server`, `--map`, `--format`)
before the command. With multiple live apps, pick the exact session ID from
`sessions`. Pin it for the whole investigation.

`events` returns up to 200 events by default. In JSON output, follow `hasMore`
and pass `nextAfterSeq` as the next `--after-seq` to read the remaining pages.
`--follow` ends after new events arrive and the app is idle, at its timeout,
or when the app disconnects. Exit **0** means the query succeeded, even when
`errors` lists application failures; inspect the response itself.

### Replay a trace into the viewer

```bash
dart run chassis_devtools:replay bug.chassis-trace.json --speed 0.1
```

This streams recorded events to the server using their original timing, scaled
by `--speed` (`0` sends as fast as possible). Use `--loop` for a repeating demo
or `--url ws://127.0.0.1:9147/ws/app` for another server. It exercises the viewer
and transport; it does not rerun application handlers or UI actions.

## Protocol

Each connected app has its own card on the home screen. Ended sessions and
trace files appear separately under **Recordings**.

To include architecture information, enable `chassis_builder:chassis_map`,
import the generated `lib/chassis_map.g.dart`, and pass
`staticMap: kDebugMode ? chassisMap : null` to `TelemetryRecorder`.
The map belongs to the session, is retained in its recording, and is used
by both the viewer and the query CLI. No server working-directory match or
Flutter asset declaration is needed. The optional `/api/map` remains a
fallback for apps without an embedded map; an explicit CLI `--map` overrides
it for one query.

Apps speak NDJSON on `/ws/app` — the trace's header line, then one event per frame (`chassis_trace/TRACE_FORMAT.md`). The optional `session.staticMap` in that first header carries the generated `chassis-map` document before any events arrive. The server resumes a session by id when the app reconnects.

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

## Development, releases, and static demo

See the [viewer development guide](../viewer/README.md) for the source workflow,
release preparation and installation checks, and building a standalone demo
with a preloaded trace. Releases are published from `build/devtools/`, prepared
by `dart run tool/devtools.dart package`; publishing the source directory is
disabled to prevent releasing an empty UI.

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
