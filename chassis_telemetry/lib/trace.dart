/// The trace model, codec, encoder, sinks, and the query layer — without
/// the recorder, and therefore without any Flutter import.
///
/// Import this library from command-line tools and servers that read or
/// write traces (`dart run` cannot load `dart:ui`); Flutter apps import
/// `package:chassis_telemetry/chassis_telemetry.dart`, which adds
/// [TelemetryRecorder] and [Telemetry].
library;

export 'src/encoding/value_encoder.dart';
export 'src/query/describe.dart';
export 'src/query/diff.dart';
export 'src/query/projections.dart';
export 'src/query/session_model.dart';
export 'src/query/static_map.dart';
export 'src/query/text.dart';
export 'src/query/value.dart';
export 'src/sinks/memory_sink.dart';
export 'src/sinks/sink.dart';
export 'src/trace/trace.dart';
