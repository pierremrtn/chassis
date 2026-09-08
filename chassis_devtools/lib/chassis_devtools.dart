/// Development tooling for chassis telemetry.
///
/// - [LiveSink] streams a running app's session to the chassis viewer over
///   a WebSocket (`dart run chassis_devtools:viewer` hosts it);
/// - [TraceFileSink] writes the session to an NDJSON file as it happens;
/// - [DevtoolsServer] is the viewer's local server, exposed for tests and
///   custom launchers — the CLI is `bin/viewer.dart`; its session query
///   routes serve `bin/query.dart` and any other client.
///
/// This library imports no Flutter code: the sinks plug into
/// `TelemetryRecorder` from `package:chassis_telemetry`, and the server runs
/// under plain `dart run`.
library;

export 'src/server/devtools_server.dart';
export 'src/server/marks.dart';
export 'src/server/session_api.dart';
export 'src/server/session_summary.dart';
export 'src/server/trace_store.dart';
export 'src/sinks/live_sink.dart';
export 'src/sinks/trace_file_sink.dart';
