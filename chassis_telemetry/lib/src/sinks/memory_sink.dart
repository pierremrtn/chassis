import 'dart:collection';

import 'package:chassis_telemetry/src/sinks/sink.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';

/// A bounded in-memory ring buffer of the most recent events.
///
/// The simplest sink: dump it to a file on demand (`TraceCodec.encodeJson(
/// sink.trace!)`), hand it to a test assertion, or keep the last minutes
/// of a session for an error report. Older events are dropped once
/// [capacity] is reached ([dropped] counts them).
class MemorySink({
  /// Maximum number of events retained. Older events are dropped first.
  final int capacity = 10000,
}) implements TelemetrySink {
  TraceHeader? _header;
  final ListQueue<TraceEvent> _buffer = ListQueue<TraceEvent>();
  int _dropped = 0;
  bool _closed = false;

  /// The session header, once the recorder has started the session.
  TraceHeader? get header => _header;

  /// The retained events, oldest first (a copy).
  List<TraceEvent> get events => List.unmodifiable(_buffer);

  /// How many events were dropped to stay under [capacity].
  int get dropped => _dropped;

  /// The retained events as a [Trace], or null before the session started.
  Trace? get trace {
    final header = _header;
    if (header == null) return null;
    return Trace(header: header, events: events);
  }

  @override
  void start(TraceHeader header) {
    _header = header;
  }

  @override
  void add(TraceEvent event) {
    if (_closed) return;
    if (_buffer.length >= capacity) {
      _buffer.removeFirst();
      _dropped++;
    }
    _buffer.addLast(event);
  }

  /// Forgets the retained events (the header is kept).
  void clear() {
    _buffer.clear();
    _dropped = 0;
  }

  @override
  Future<void> close() async {
    _closed = true;
  }
}
