import 'dart:async';
import 'dart:io';

/// Appends lines to a file in small, durable batches.
///
/// `dart:io`'s `IOSink` rejects writes while a `flush()` is pending, which
/// makes "flush every N events" fragile. This writer keeps its own queue
/// and appends it with `writeAsString(mode: append, flush: true)` on a
/// short timer, serialized — every batch is on disk within [latency] of
/// the last line, and a hard crash loses at most that window.
class NdjsonWriter({
  required final File file,

  /// How long lines wait in memory before the next append.
  final Duration latency = const Duration(milliseconds: 100),
}) {
  final StringBuffer _pending = StringBuffer();
  Future<void> _chain = Future<void>.value();
  Timer? _timer;
  bool _closed = false;
  bool _created = false;

  /// Queues one line (a newline is appended).
  void writeLine(String line) {
    if (_closed) return;
    _pending.writeln(line);
    _timer ??= Timer(latency, _flushPending);
  }

  /// Appends everything queued so far. Returns when it is on disk.
  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    _flushPending();
    return _chain;
  }

  /// Flushes and stops accepting lines.
  Future<void> close() async {
    await flush();
    _closed = true;
  }

  void _flushPending() {
    _timer = null;
    if (_pending.isEmpty) return;
    final chunk = _pending.toString();
    _pending.clear();
    _chain = _chain.then((_) async {
      if (!_created) {
        await file.parent.create(recursive: true);
        _created = true;
      }
      await file.writeAsString(chunk, mode: FileMode.append, flush: true);
    });
  }
}
