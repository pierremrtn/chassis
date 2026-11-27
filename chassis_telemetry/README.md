# chassis_telemetry

[![pub package](https://img.shields.io/pub/v/chassis_telemetry.svg)](https://pub.dev/packages/chassis_telemetry)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

Runtime telemetry for **[Chassis](https://pub.dev/packages/chassis)** applications. It records every ViewModel, dispatch, state change, and watch as a typed, versioned **trace** — the artifact the chassis viewer renders as a live map, a timeline, and an event inspector, and that a coding agent can inspect to investigate a bug.

* **`TelemetryRecorder`** — the shipped `ChassisTelemetry` implementation: turns the framework's hooks into `TraceEvent`s and hands them to sinks, synchronously, with bounded and redacted payloads
* **`TelemetrySink`** / **`MemorySink`** — where events go; the ring buffer is the simplest sink (dump it on demand). `chassis_devtools` adds the live socket to the viewer and file sinks
* **`Telemetry.log`** — custom events from anywhere (an HTTP interceptor marking the session expired, a connectivity change)
* **Uncaught errors** — what `FlutterError.onError` and `PlatformDispatcher.onError` see (a widget's build that threw, an unawaited future that failed) is recorded next to the flows it interrupted, the handlers that were there called afterwards (`captureUncaughtErrors: false` opts out); `Telemetry.error` for the errors the app catches itself
* **The trace format** — [`TRACE_FORMAT.md`](../chassis_trace/TRACE_FORMAT.md) and [`trace.schema.json`](../chassis_trace/trace.schema.json): the contract between this package and every consumer
* **The query layer** (from `chassis_trace`, re-exported by `package:chassis_telemetry/trace.dart`) — `SessionModel` derives flows, tracks, state histories, and errors from a trace, live or recorded; `overviewOf`, `eventsWhere`, `chainOf`, `stateOf`, `errorsOf` answer the questions a debugger asks, in JSON or compact text. Dart-only tools should depend directly on `chassis_trace` to avoid a Flutter SDK dependency.

## Install

Use a Flutter SDK with **Dart 3.13+**. In an existing Chassis app:

```bash
flutter pub add chassis_telemetry
# Also add the live sink, viewer, and query CLI if you want live debugging.
flutter pub add chassis_devtools
```

Wire the recorder at the composition root. Keep the repository arguments and
app imports from your own `main.dart`:

```dart
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

void main() {
  Chassis.initialize(
    AppMediator(),
    telemetry: kDebugMode
        ? TelemetryRecorder(
            sinks: [MemorySink()],
            app: 'my_app',
            environment: 'debug',
          )
        : null,
  );
  runApp(const MyApp());
}
```

The framework observes existing ViewModels, dispatches, and state changes.
This example records only debug builds. Add `LiveSink.localhost()` to the sinks
and import `package:chassis_devtools/chassis_devtools.dart` to connect the app
to the viewer. The [setup guide](https://pierremrtn.github.io/chassis/07_telemetry/)
covers the server, devices, screenshots, and static map.

To carry the static architecture with each session, enable
`chassis_builder:chassis_map`, import its generated `chassis_map.g.dart`, and
pass `staticMap: kDebugMode ? chassisMap : null` to `TelemetryRecorder`.
The map is included in the initialization header for every sink, so live
viewers and saved traces do not depend on the server's working directory.

## Export a memory trace

Keep a reference to the sink if you want to export it later:

```dart
final memory = MemorySink(capacity: 10000);
final recorder = TelemetryRecorder(sinks: [memory], app: 'my_app');
Chassis.initialize(AppMediator(), telemetry: recorder);

// Later, after reproducing the behavior:
final trace = memory.trace;
if (trace != null) {
  final json = TraceCodec.encodeJson(trace);
  // Save `json` through your app's file/export mechanism.
}
```

`MemorySink` retains the latest 10,000 events by default; `memory.dropped`
counts events removed to stay within capacity. A bounded buffer may no longer
contain the start of a flow. The viewer accepts the exported JSON, and
`dart run chassis_devtools:query --file bug.chassis-trace.json overview` reads
it without a running server. Call `await recorder.close()` when explicitly
ending a recording to close its sinks and release error-capture hooks.

## Readable payloads and errors

Expose message inputs through `params` and state/result/event fields through
`toJson()`. Nested values are encoded recursively; `Async<T>` retains its
loading/data/error shape and previous value. Without `toJson()`, an ordinary
object falls back to `toString()`, which limits field inspection and diffs.

```dart
Telemetry.log('session.expired', data: {'status': 401});
// For an error your app catches itself:
Telemetry.error(error, stackTrace);
```

Uncaught framework and isolate errors are captured by default, with their
source and context; handlers already installed are still called. Set
`captureUncaughtErrors: false` on the recorder to opt out. The viewer's
**Errors** tab and the CLI's `errors` command include failed dispatch/watch
results and uncaught errors.

For the cursor → reproduction → causal chain → regression test workflow,
see [Debugging with agents](https://pierremrtn.github.io/chassis/08_agent_debugging/).

## Privacy

Payloads are the business data. The encoder redacts the values of keys named like secrets before they reach any sink (`password`, `token`, `accessToken`, `authorization`, `apiKey`, ... — `ValueEncoder.redactedKeys`), caps depth, collection, and string sizes, and never retains the objects it observes.

Extend the default key set rather than replacing it accidentally:

```dart
const encoder = ValueEncoder(
  redactedKeys: {...defaultRedactedKeys, 'email', 'sessioncookie'},
);
```

Pass it as `TelemetryRecorder(encoder: encoder, sinks: [...])`. Custom keys
must be lowercase. Key-based redaction does not sanitize arbitrary text in
`toString()`, error messages, or stack traces; review recordings before sharing.

This package is part of the Chassis framework — start with the **[chassis package](https://pub.dev/packages/chassis)** or the **[documentation](https://pierremrtn.github.io/chassis/)**.

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
