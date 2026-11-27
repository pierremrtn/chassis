import 'dart:io';

import 'package:chassis_devtools/src/sinks/ndjson_writer.dart';
import 'package:chassis_trace/chassis_trace.dart';

/// Writes the session to a file as it happens, in the NDJSON form (header
/// line, then one event per line — `TRACE_FORMAT.md` § Documents).
///
/// Incremental and durable: lines reach the disk within ~100 ms, so a
/// session that crashes still leaves a readable trace. Open the file in
/// the viewer (`dart run chassis_devtools:viewer path/to/trace`), or drop
/// it on the home screen.
///
/// `dart:io` only — not available on Flutter web (use [LiveSink] there).
///
/// ```dart
/// TelemetryRecorder(
///   sinks: [TraceFileSink.path('build/last-session.chassis-trace.ndjson')],
/// );
/// ```
class TraceFileSink implements TelemetrySink {
  TraceFileSink(File file) : _writer = NdjsonWriter(file: file);

  TraceFileSink.path(String path) : this(File(path));

  final NdjsonWriter _writer;

  /// The file being written.
  File get file => _writer.file;

  @override
  void start(TraceHeader header) {
    _writer.writeLine(TraceCodec.encodeHeaderLine(header));
  }

  @override
  void add(TraceEvent event) {
    _writer.writeLine(TraceCodec.encodeEventLine(event));
  }

  /// Forces everything queued so far onto the disk.
  Future<void> flush() => _writer.flush();

  @override
  Future<void> close() => _writer.close();
}
