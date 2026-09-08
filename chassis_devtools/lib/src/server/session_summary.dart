/// One row of the viewer's session list — a live session held in memory by
/// the server, or a trace file it knows about.
class const SessionSummary({
  /// Opaque id used in `/api/sessions/:id` and the WebSocket protocol.
  required final String id,

  /// `live` (received over the app socket, held in memory) or `file`.
  required final String source,

  /// Whether the app is still connected (live sessions only).
  required final bool live,
  final String? app,
  final String? environment,
  final String? device,
  final String? platform,
  required final DateTime startedAt,
  final DateTime? endedAt,
  required final int eventCount,

  /// `t` of the last event — the recorded span, in microseconds.
  required final int durationUs,

  /// For files: the file name and absolute path.
  final String? fileName,
  final String? path,
}) {
  Map<String, Object?> toJson() => {
    'id': id,
    'source': source,
    'live': live,
    if (app != null) 'app': app,
    if (environment != null) 'environment': environment,
    if (device != null) 'device': device,
    if (platform != null) 'platform': platform,
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (endedAt != null) 'endedAt': endedAt!.toUtc().toIso8601String(),
    'eventCount': eventCount,
    'durationUs': durationUs,
    if (fileName != null) 'fileName': fileName,
    if (path != null) 'path': path,
  };
}
