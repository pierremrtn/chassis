# Changelog

## 0.1.0

- Initial release: `TelemetryRecorder` (the `ChassisTelemetry`
  implementation), `ValueEncoder`, `TelemetrySink` + `MemorySink`,
  `Telemetry.log`, and the versioned trace format (`TRACE_FORMAT.md`,
  `trace.schema.json`).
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
