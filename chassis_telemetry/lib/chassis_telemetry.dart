/// Runtime telemetry for chassis applications.
///
/// [TelemetryRecorder] implements the framework's observation point
/// (`ChassisTelemetry`) and records every ViewModel, dispatch, state change,
/// and watch as a typed, versioned trace — the artifact the chassis viewer
/// renders and a coding agent reads as a bug report. Install it once:
///
/// ```dart
/// final recorder = TelemetryRecorder(sinks: [MemorySink()], app: 'todo');
/// Chassis.initialize(AppMediator(...), telemetry: recorder);
/// ```
///
/// Sinks decide where events go: [MemorySink] keeps a ring buffer; the
/// `chassis_devtools` package adds the live socket to the viewer and file
/// sinks. [Telemetry.log] records custom events from anywhere.
///
/// The trace format is the contract: see `TRACE_FORMAT.md` and
/// `trace.schema.json` in the `chassis_trace` package. Dart-only tools import
/// `package:chassis_trace/chassis_trace.dart`; this library re-exports it.
library;

export 'src/recorder.dart';
export 'trace.dart';
