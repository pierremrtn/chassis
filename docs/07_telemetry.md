# Telemetry & the viewer

Chassis records the path from a ViewModel's intent to the handler's result and the state the UI receives. The viewer lets you explore that trace as an architecture map, a timeline, and an event inspector. The [query CLI](08_agent_debugging.md) exposes the same evidence to humans and coding agents in the terminal.

![Architecture map in the Chassis viewer, connecting ViewModels to messages and handlers](assets/viewer/overview.jpg)

*The screenshots on this page use the current viewer and its bundled sample trace, opened as a recorded session.*

## What runs where

| Component | Role |
|---|---|
| `chassis_flutter` | Framework hooks observe ViewModel lifecycles, dispatches, state changes, and events |
| `chassis_telemetry` | `TelemetryRecorder` encodes those observations and sends them to sinks inside the app |
| `chassis_trace` | Trace codecs, sink contracts, and session queries shared by Flutter apps and Dart-only tools |
| `chassis_devtools` | `LiveSink` connects the app to the desktop server; `viewer` serves the UI and records sessions; `query` reads live or recorded traces |
| `chassis_builder:chassis_map` | Optional builder generates a static architecture map, including code the session has not exercised |
| `chassis_lint` | [Analyzer checks](09_linting.md) catch architecture mistakes before you run the app |

## Set up the app

Use a Flutter SDK with Dart **3.13 or later**, as required by this repository's packages. From an app that already uses `chassis_flutter`, add the recorder and live tooling:

```bash
flutter pub add chassis_telemetry chassis_devtools
```

Both belong in `dependencies` when imported by `lib/main.dart`. Inside this repository, the [todo example](https://github.com/pierremrtn/chassis/tree/main/examples/todo) already resolves them through local paths.

Install telemetry at the composition root, before creating ViewModels. This example assumes the app's existing `AppMediator` and `MyApp` classes; keep your mediator's repository arguments:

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

This setup records only debug builds. The framework observes your existing dispatches and state changes; you do not need to add logging to each handler or ViewModel. Omitting `telemetry:` leaves the observation hooks inactive.

### Make payloads useful

Message parameters come from `Command.params` / `Query.params`. States, results, and events with `toJson()` expose their fields to the inspector and CLI; other objects fall back to `toString()`. `Async<T>` keeps its loading/data/error shape and previous value.

```dart
// On a command or query:
@override
Map<String, Object?> get params => {'todoId': todoId};

// On a state class:
Map<String, Object?> toJson() => {'todos': todos, 'filter': filter};
```

Values returned by `toJson()` are recursively encoded, so an `Async<T>` field can be returned directly. Add `toJson()` to nested domain objects too when their fields matter to the diagnosis. Keep secrets out of both `params` and `toJson()`.

## Start the viewer

Install the tool once with a Dart 3.13+ SDK, then start it from any directory:

```bash
dart install chassis_devtools
chassis-devtools
```

The installation includes the web UI and needs neither Flutter nor Node.js.
`chassis-devtools query` and `chassis-devtools replay` provide the other tools.
Alternatively, from the **app root**, use the version in its dependencies:

```bash
dart run chassis_devtools:viewer
```

The server opens [http://127.0.0.1:9137](http://127.0.0.1:9137), discovers `./chassis_map.json` if present, and accepts app connections at `ws://127.0.0.1:9137/ws/app`. Launch the app, then open its card under **Live sessions**. Every connected session gets its own card; ended sessions remain under **Recordings**. `--no-open` keeps the server running without opening a browser, which is useful for agents using only the CLI.

To explore the tool without an app, click **Open the sample trace** on the home screen. It demonstrates dropped and queued commands, debounced searches, superseded results, state diffs, and errors. The [viewer development guide](https://github.com/pierremrtn/chassis/tree/main/viewer#develop) covers working from source and [building a static online demo](https://github.com/pierremrtn/chassis/tree/main/viewer#standalone-online-demo) with a preloaded trace.

### Connect a device

| App target | Connection |
|---|---|
| Desktop app or iOS simulator on this machine | `LiveSink.localhost()` |
| Android device connected by USB | Connect it before starting the viewer; the CLI runs `adb reverse tcp:9137 tcp:9137` when `adb` is on PATH. Run that command yourself if you connect it later. |
| Android emulator | `LiveSink(Uri.parse('ws://10.0.2.2:9137/ws/app'))` |
| Device on your LAN | Start the viewer with `--host 0.0.0.0`; use `LiveSink(Uri.parse('ws://YOUR_HOST_IP:9137/ws/app'))` in the app. |

If you change `--port`, use the same port in the sink and the [query CLI's `--server` option](08_agent_debugging.md#select-the-right-session). `LiveSink` retries while the viewer is unavailable and buffers up to 20,000 lines by default; older buffered lines can be dropped if it stays disconnected.

## Inspect a session

**Overview** focuses on the architecture. Select a ViewModel, message, or handler to inspect its relationships. With a static map, dependencies and source locations are available too.

**Debug** adds the event log and timeline. Use **Log**, **Flow**, **State**, and **Errors** to narrow the event list. Click a result to inspect the dispatch that produced it:

![Debug mode with the Errors tab, timeline tracks, and a failing query's causal chain](assets/viewer/debug-errors.jpg)

The timeline has one track per ViewModel instance, spans for commands and reads, lanes for concurrent watches, markers for state changes and events, and a separate row for uncaught errors. Policy badges explain `dropped`, `queued`, `debounced`, and `superseded` operations.

The playhead controls the time shown by the map. Scrub it, step between events with the arrow controls, or play the recording with **Space**. **All** shows the available architecture, **Used** shows what the session had exercised by that point, and **Active** shows ViewModels alive at that point. Collapse or resize the map, events, and timeline panels to focus on the evidence you need.

Select a `stateChanged` event to compare the previous and next state:

![State inspector highlighting the FoodSearchState text change from grap to grape](assets/viewer/state-diff.jpg)

## Record and reopen a bug

There are two recording mechanisms:

| Mechanism | What it retains |
|---|---|
| Server persistence | Every live session received by the server is written under `~/.chassis/traces` by default, even if you never press Record |
| **Record → Stop → Save trace** in the viewer | A focused trace of a reproduction, starting from the currently alive ViewModels, their state, and open flows |

**Record** restarts the view at the capture boundary; **Stop** freezes that capture. **Save trace** downloads it as a `.chassis-trace.json` file. **Clear** restarts the view without starting a recording. The server's full-session recording is independent of these controls.

Recent sessions can be reopened from the home screen and deleted there individually or together. By default, the server retains the newest **30 recordings**, up to **200 MB** in total, for **30 days**. Empty sessions are not kept. Configure the directory and limits with `--traces-dir`, `--max-recordings`, and `--max-size`; `--no-persist` disables new disk recordings.

Open an exported trace by dropping it on the home screen or passing it to the viewer:

```bash
dart run chassis_devtools:viewer bug.chassis-trace.json
```

An agent can read it without a server or browser:

```bash
dart run chassis_devtools:query --file bug.chassis-trace.json overview
dart run chassis_devtools:query --file bug.chassis-trace.json errors
```

Both the JSON document and NDJSON trace formats are supported. For direct file recording on platforms with `dart:io`, `chassis_devtools` also provides `TraceFileSink.path(...)`. For an in-memory export, see the [`MemorySink` example](https://github.com/pierremrtn/chassis/tree/main/chassis_telemetry#export-a-memory-trace).

## Add the static architecture map

The trace alone reveals the ViewModels, messages, and handlers that ran. Enable this builder to include the whole application and navigate from runtime names to source files:

```yaml
# build.yaml
targets:
  $default:
    builders:
      chassis_builder:chassis_map:
        enabled: true
```

```bash
dart run build_runner build
```

This writes `chassis_map.json` at the package root and `lib/chassis_map.g.dart`, which exports the same map as a Dart constant. Commit both deterministic outputs and regenerate them when wiring changes.

```dart
import 'package:my_app/chassis_map.g.dart';

final telemetry = TelemetryRecorder(
  sinks: [if (kDebugMode) LiveSink.localhost()],
  staticMap: kDebugMode ? chassisMap : null,
);
```

The map is sent with the session's initialization header over WebSocket, then retained in recorded and exported traces. Each app brings its own map, even when several apps share a viewer server. The server no longer needs to run from that app's directory; it only needs access to the `chassis_devtools` command. This works on web and mobile without an asset declaration.

For apps without an embedded map, the viewer still discovers `./chassis_map.json`, accepts `--map path/to/chassis_map.json`, or lets you load the file in the UI. A map imported while viewing a session stays with that session and is included when saving its trace.

The map connects ViewModels → messages → handlers → dependencies. Repository ports are folded into their implementations when known. Dispatch and handler edges distinguish declared wiring from observed behavior; an unobserved edge means the recording has not exercised it, not that the code is necessarily unused. The [map format](https://github.com/pierremrtn/chassis/blob/main/chassis_builder/MAP_FORMAT.md) describes the static analysis and its limits.

## Custom events and uncaught errors

Use custom events for context outside a Chassis dispatch, such as a connectivity change or expired session:

```dart
Telemetry.log('session.expired', data: {'status': 401});
```

`TelemetryRecorder` captures reports from `FlutterError.onError` and `PlatformDispatcher.onError` by default, then calls the handlers that were already installed. The trace distinguishes `framework`, `isolate`, and `manual` error sources. Repeated identical errors within the coalescing window are counted to limit noise. Set `captureUncaughtErrors: false` to leave those handlers untouched.

For errors your app catches itself, call `Telemetry.error(error, stackTrace)`. The viewer's **Errors** tab and `query errors` include both failed dispatch/watch results and uncaught errors; an uncaught error may have no owning dispatch or ViewModel.

## Payloads and boundaries

The default encoder redacts values under known secret keys such as `password`, `token`, `accessToken`, and `authorization` before sending them to any sink. It bounds nesting depth, collections, strings, and stack traces, and retains encoded values rather than application objects. Add application-specific keys while preserving the defaults:

```dart
const encoder = ValueEncoder(
  redactedKeys: {...defaultRedactedKeys, 'email', 'sessioncookie'},
);
```

Pass that encoder to `TelemetryRecorder(encoder: encoder, sinks: [...])`. Custom keys must be lowercase; matching is case-insensitive. Key-based redaction does not sanitize arbitrary text inside `toString()`, error messages, or stack traces. Review a trace before sharing it.

The server binds to loopback by default. Binding to `0.0.0.0` makes trace access available on the network; use it on a trusted development network. A trace records observed behavior, not arbitrary repository internals or a deterministic replay of application execution. The `replay` CLI streams recorded events into the viewer for demos; it does not rerun handlers.

For the event contract, see [TRACE_FORMAT.md](https://github.com/pierremrtn/chassis/blob/main/chassis_trace/TRACE_FORMAT.md) and [trace.schema.json](https://github.com/pierremrtn/chassis/blob/main/chassis_trace/trace.schema.json). Continue with [Debugging with agents](08_agent_debugging.md) for the terminal workflow and troubleshooting.
