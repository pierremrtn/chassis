# chassis_telemetry

[![pub package](https://img.shields.io/pub/v/chassis_telemetry.svg)](https://pub.dev/packages/chassis_telemetry)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

Runtime telemetry for **[Chassis](https://pub.dev/packages/chassis)** applications. It records every ViewModel, dispatch, state change, and watch as a typed, versioned **trace** — the artifact the chassis viewer renders as a live map, a timeline, and an event inspector, and that a coding agent reads as a complete, unambiguous bug report.

* **`TelemetryRecorder`** — the shipped `ChassisTelemetry` implementation: turns the framework's hooks into `TraceEvent`s and hands them to sinks, synchronously, with bounded and redacted payloads
* **`TelemetrySink`** / **`MemorySink`** — where events go; the ring buffer is the simplest sink (dump it on demand). `chassis_devtools` adds the live socket to the viewer and file sinks
* **`Telemetry.log`** — custom events from anywhere (an HTTP interceptor marking the session expired, a connectivity change)
* **Uncaught errors** — what `FlutterError.onError` and `PlatformDispatcher.onError` see (a widget's build that threw, an unawaited future that failed) is recorded next to the flows it interrupted, the handlers that were there called afterwards (`captureUncaughtErrors: false` opts out); `Telemetry.error` for the errors the app catches itself
* **The trace format** — [`TRACE_FORMAT.md`](TRACE_FORMAT.md) and [`trace.schema.json`](trace.schema.json): the contract between this package and every consumer
* **The query layer** (`package:chassis_telemetry/trace.dart`, no Flutter import) — `SessionModel` derives flows, tracks, state histories, and errors from a trace, live or recorded; `overviewOf`, `eventsWhere`, `chainOf`, `stateOf`, `errorsOf` answer the questions a debugger asks, in JSON or compact text. `dart run chassis_devtools:query` and the viewer are built on it

## Install

```dart
void main() {
  final recorder = TelemetryRecorder(
    sinks: [MemorySink()],
    app: 'evolveme',
    environment: 'preprod',
  );
  Chassis.initialize(AppMediator(...), telemetry: recorder);
  runApp(const MyApp());
}
```

Nothing else changes: ViewModels, handlers, and widgets are observed by the framework itself. Telemetry off (`Chassis.initialize` without `telemetry:`) costs nothing.

## Privacy

Payloads are the business data. The encoder redacts the values of keys named like secrets before they reach any sink (`password`, `token`, `accessToken`, `authorization`, `apiKey`, ... — `ValueEncoder.redactedKeys`), caps depth, collection, and string sizes, and never retains the objects it observes.

This package is part of the Chassis framework — start with the **[chassis package](https://pub.dev/packages/chassis)** or the **[documentation](https://pierremrtn.github.io/chassis/)**.

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
