# Changelog

## Unreleased

- Move trace types, sinks, codecs, and queries to the Dart-only `chassis_trace`
  package. Existing public imports continue to re-export the same APIs.
- Add optional `staticMap` session metadata to `TelemetryRecorder` and
  `TraceHeader`; preserve it in both trace formats and use it in query graphs.
- Bound traversal of lazy iterables by `maxItems` plus one lookahead;
  omit the truncation count when determining it would require traversal.

## 0.1.0

- Initial release: `TelemetryRecorder` (the `ChassisTelemetry`
  implementation), `ValueEncoder`, `TelemetrySink` + `MemorySink`,
  `Telemetry.log`, and the versioned trace format (`TRACE_FORMAT.md`,
  `trace.schema.json`).
- Uncaught errors in the trace: by default the recorder chains onto
  `FlutterError.onError` and `PlatformDispatcher.onError`
  (`captureUncaughtErrors: false` opts out) and records what they see as
  `uncaughtError` events — `source`
  (`framework`, `isolate`, `manual`), `fatal`, the framework's `library` and
  `context`, the stack trace; identical errors within `errorRepeatWindow`
  (1 s) are coalesced into a count — then calls the previous handlers, so
  nothing is swallowed. `Telemetry.error` / `TelemetryRecorder.recordError`
  record the errors the app catches itself. The query layer lists them with
  `errorsOf` (no flow, no chain; `source`, `context`, `fatal`) and counts
  them in the overview.
- Query layer, exported by `package:chassis_telemetry/trace.dart`
  (Flutter-free): `SessionModel` (flows by `dispatchId`, tracks by
  ViewModel instance, state histories, errors — built from a trace or fed
  incrementally), `describeEvent` / `chainLabel` / `payloadOf`,
  `diffValues` / `changedFields`, the projections `overviewOf`,
  `eventsWhere` (filters + `afterSeq` cursor + `limit`), `chainOf`,
  `stateOf` (at a `seq` or a `t`, with diff), `errorsOf`, the static map
  reader `StaticMap` + `buildGraph` (provenance `inferred` / `confirmed` /
  `runtime-only`), and compact text renderings of each. The viewer's
  `model/*.ts` and this layer give the same answers on the same trace.
