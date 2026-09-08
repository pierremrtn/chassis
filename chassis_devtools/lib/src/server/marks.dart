import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

/// An annotation an agent (or a human) puts on a session: "the
/// reproduction starts here". A mark is a cursor — the `seq` and `t` of
/// the session at the instant it was placed — plus a label.
///
/// Marks are server-side annotations, not trace events: `seq` is dense and
/// minted by the app, so nothing can be inserted into the trace from the
/// outside. They live next to the recording in a sidecar file
/// (`<trace>.marks.json`), so they survive a restart and travel with the
/// file.
class const Mark({
  /// `seq` of the last event when the mark was placed — events after the
  /// mark have `seq > this`.
  required final int seq,

  /// The session clock at the mark, in microseconds since `startedAt`
  /// (estimated from the wall clock for a live session; the last event's
  /// `t` for a recording).
  required final int t,
  required final String label,

  /// Wall-clock instant of the mark (UTC).
  required final DateTime at,
}) {
  factory Mark.fromJson(Map<String, Object?> json) => Mark(
    seq: (json['seq'] as num).toInt(),
    t: (json['t'] as num).toInt(),
    label: json['label'] as String? ?? '',
    at: DateTime.parse(json['at'] as String),
  );

  Map<String, Object?> toJson() => {
    'seq': seq,
    't': t,
    'label': label,
    'at': at.toUtc().toIso8601String(),
  };
}

/// Reads and writes the marks sidecar of a trace file.
abstract final class MarkStore {
  /// The sidecar of a trace file: `x.chassis-trace.ndjson` →
  /// `x.marks.json`.
  static File sidecarFor(File trace) {
    var name = p.basename(trace.path);
    for (final ext in const ['.chassis-trace.ndjson', '.chassis-trace.json']) {
      if (name.endsWith(ext)) {
        name = name.substring(0, name.length - ext.length);
        break;
      }
    }
    return File(p.join(trace.parent.path, '$name.marks.json'));
  }

  /// The marks of a trace file (none when there is no sidecar, or it
  /// cannot be read).
  static List<Mark> read(File trace) {
    final sidecar = sidecarFor(trace);
    if (!sidecar.existsSync()) return const [];
    try {
      final json = jsonDecode(sidecar.readAsStringSync());
      return [for (final m in (json as List)) Mark.fromJson((m as Map).cast())];
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    } on FileSystemException {
      return const [];
    }
  }

  /// Writes the marks of a trace file (the whole list).
  static void write(File trace, List<Mark> marks) {
    final sidecar = sidecarFor(trace);
    sidecar.parent.createSync(recursive: true);
    sidecar.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert([for (final m in marks) m.toJson()])}\n',
    );
  }
}
