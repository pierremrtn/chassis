import 'dart:convert';

/// Name of the trace format, written in every trace header.
const String traceFormatName = 'chassis-trace';

/// Version of the trace format produced by this package. Bumped on every
/// change a consumer can observe (see `TRACE_FORMAT.md`).
const int traceFormatVersion = 1;

/// The kinds of event a trace carries — the exact vocabulary of
/// `ChassisTelemetry`, plus [custom] for `Telemetry.log` and
/// [uncaughtError] for the errors nobody caught, outside any flow.
enum TraceEventKind {
  viewModelCreated,
  viewModelDisposed,
  stateChanged,
  eventSent,
  dispatchRequested,
  policyOutcome,
  dispatchSent,
  resultReceived,
  watchStarted,
  watchEmission,
  watchEnded,
  custom,
  uncaughtError;

  static TraceEventKind parse(String name) => values.firstWhere(
    (kind) => kind.name == name,
    orElse: () => throw FormatException('Unknown trace event kind "$name"'),
  );
}

/// Identity of one ViewModel instance within a session: its runtime type
/// and a per-session instance number (the first instance created is 1).
class const VmRef({required final String type, required final int id}) {
  factory VmRef.fromJson(Map<String, Object?> json) =>
      VmRef(type: json['type'] as String, id: json['id'] as int);

  Map<String, Object?> toJson() => {'type': type, 'id': id};

  @override
  bool operator ==(Object other) =>
      other is VmRef && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);

  @override
  String toString() => '$type#$id';
}

/// One entry of the handler registry, as written in the trace header: the
/// message type, the handler type it dispatches to, and the handler kind
/// (`command`, `read`, or `watch`).
class const TraceHandler({
  required final String message,
  required final String handler,
  required final String kind,
}) {
  factory TraceHandler.fromJson(Map<String, Object?> json) => TraceHandler(
    message: json['message'] as String,
    handler: json['handler'] as String,
    kind: json['kind'] as String,
  );

  Map<String, Object?> toJson() => {
    'message': message,
    'handler': handler,
    'kind': kind,
  };

  @override
  bool operator ==(Object other) =>
      other is TraceHandler &&
      other.message == message &&
      other.handler == handler &&
      other.kind == kind;

  @override
  int get hashCode => Object.hash(message, handler, kind);

  @override
  String toString() => '$message → $handler ($kind)';
}

/// Session metadata: who produced the trace, where, and when `t = 0` was.
///
/// Every field but [id] and [startedAt] is optional — the recorder fills
/// what it knows, the app labels the rest (`app`, `environment`, `device`).
class const TraceHeader({
  /// Unique id of the recording session.
  required final String id,

  /// Wall-clock instant of `t = 0` (UTC). Event timestamps are offsets from
  /// it, in microseconds.
  required final DateTime startedAt,

  /// Human label of the application (e.g. `evolveme`).
  final String? app,

  /// Human label of the build flavor / environment (e.g. `preprod`).
  final String? environment,

  /// Human label of the device (e.g. `Pixel 8 Pro · Android 15`).
  final String? device,

  /// Target platform name (`android`, `iOS`, `macOS`, `web`, ...).
  final String? platform,

  /// Whether the app ran in debug mode.
  final bool? debug,

  /// The producer of the trace (e.g. `chassis_telemetry 0.1.0`).
  final String? recorder,

  /// Free-form labels (build number, git sha, ...). Never put user data here.
  final Map<String, String> labels = const {},

  /// The mediator's handler registry at installation — lets a viewer name
  /// the handler behind every dispatch without the static map.
  final List<TraceHandler> handlers = const [],

  /// The generated `chassis-map` document for this build. Sent with the
  /// session header and retained in recordings, independently of the
  /// viewer server's working directory. Optional for older producers.
  final Map<String, Object?>? staticMap,
}) {
  factory TraceHeader.fromJson(Map<String, Object?> json) => TraceHeader(
    id: json['id'] as String,
    startedAt: DateTime.parse(json['startedAt'] as String),
    app: json['app'] as String?,
    environment: json['environment'] as String?,
    device: json['device'] as String?,
    platform: json['platform'] as String?,
    debug: json['debug'] as bool?,
    recorder: json['recorder'] as String?,
    labels: {
      for (final e in ((json['labels'] as Map?) ?? const {}).entries)
        e.key as String: e.value as String,
    },
    handlers: [
      for (final h in (json['handlers'] as List?) ?? const [])
        TraceHandler.fromJson((h as Map).cast<String, Object?>()),
    ],
    staticMap: (json['staticMap'] as Map?)?.cast<String, Object?>(),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'startedAt': startedAt.toUtc().toIso8601String(),
    if (app != null) 'app': app,
    if (environment != null) 'environment': environment,
    if (device != null) 'device': device,
    if (platform != null) 'platform': platform,
    if (debug != null) 'debug': debug,
    if (recorder != null) 'recorder': recorder,
    if (labels.isNotEmpty) 'labels': labels,
    'handlers': [for (final h in handlers) h.toJson()],
    if (staticMap != null) 'staticMap': staticMap,
  };

  /// Copies this header with another handler registry.
  TraceHeader withHandlers(List<TraceHandler> handlers) => TraceHeader(
    id: id,
    startedAt: startedAt,
    app: app,
    environment: environment,
    device: device,
    platform: platform,
    debug: debug,
    recorder: recorder,
    labels: labels,
    handlers: handlers,
    staticMap: staticMap,
  );
}

/// One recorded event: a common envelope plus kind-specific [data].
///
/// The envelope is [seq] (1-based, dense), [t] (microseconds since the
/// session's `startedAt`), [kind], and — when the event belongs to a
/// ViewModel and/or a dispatch flow — [vm] and [dispatchId]. Everything
/// else is the kind's payload, already JSON-ready (see `TRACE_FORMAT.md`
/// for each kind's fields), flattened into the event object on the wire.
class const TraceEvent({
  required final int seq,
  required final int t,
  required final TraceEventKind kind,
  final int? dispatchId,
  final VmRef? vm,
  final Map<String, Object?> data = const {},
}) {
  /// Envelope keys — everything else in an event object is payload.
  static const Set<String> envelopeKeys = {
    'seq',
    't',
    'kind',
    'dispatchId',
    'vm',
  };

  factory TraceEvent.fromJson(Map<String, Object?> json) => TraceEvent(
    seq: json['seq'] as int,
    t: json['t'] as int,
    kind: TraceEventKind.parse(json['kind'] as String),
    dispatchId: json['dispatchId'] as int?,
    vm: json['vm'] == null
        ? null
        : VmRef.fromJson((json['vm'] as Map).cast<String, Object?>()),
    data: {
      for (final e in json.entries)
        if (!envelopeKeys.contains(e.key)) e.key: e.value,
    },
  );

  Map<String, Object?> toJson() => {
    'seq': seq,
    't': t,
    'kind': kind.name,
    if (dispatchId != null) 'dispatchId': dispatchId,
    if (vm != null) 'vm': vm!.toJson(),
    ...data,
  };

  @override
  String toString() =>
      'TraceEvent#$seq ${kind.name}'
      '${dispatchId == null ? '' : ' #$dispatchId'}'
      '${vm == null ? '' : ' $vm'}'
      ' t=$tµs';
}

/// A complete trace: the session header and its events, in [TraceEvent.seq]
/// order.
class const Trace({
  required final TraceHeader header,
  required final List<TraceEvent> events,
}) {
  /// The JSON document form (`TRACE_FORMAT.md` § Documents).
  Map<String, Object?> toJson() => {
    'format': traceFormatName,
    'version': traceFormatVersion,
    'session': header.toJson(),
    'events': [for (final e in events) e.toJson()],
  };

  factory Trace.fromJson(Map<String, Object?> json) {
    TraceCodec.checkFormat(json);
    return Trace(
      header: TraceHeader.fromJson(
        (json['session'] as Map).cast<String, Object?>(),
      ),
      events: [
        for (final e in (json['events'] as List?) ?? const [])
          TraceEvent.fromJson((e as Map).cast<String, Object?>()),
      ],
    );
  }
}

/// Encoding and decoding of traces, in both wire forms: the JSON document
/// (a whole trace) and NDJSON (one header line, then one event per line —
/// the streaming form used by files written incrementally and by the live
/// protocol).
abstract final class TraceCodec {
  /// Encodes a whole trace as a JSON document.
  static String encodeJson(Trace trace, {bool pretty = false}) =>
      (pretty ? const JsonEncoder.withIndent('  ') : const JsonEncoder())
          .convert(trace.toJson());

  /// The NDJSON header line: the session header with `format`/`version`,
  /// without events.
  static String encodeHeaderLine(TraceHeader header) => jsonEncode({
    'format': traceFormatName,
    'version': traceFormatVersion,
    'session': header.toJson(),
  });

  /// One NDJSON event line.
  static String encodeEventLine(TraceEvent event) => jsonEncode(event.toJson());

  /// Decodes either wire form. The document form starts with a JSON object
  /// carrying `events`; anything else is read line by line as NDJSON (blank
  /// lines ignored).
  static Trace decode(String source) {
    final trimmed = source.trimLeft();
    if (trimmed.isEmpty) {
      throw const FormatException('Empty trace');
    }
    // Fast path: a document has its events inline. Try it first; a header
    // line alone also parses as a document (without events).
    final firstNewline = trimmed.indexOf('\n');
    final firstLine = firstNewline == -1
        ? trimmed
        : trimmed.substring(0, firstNewline);
    if (firstNewline == -1 || _looksLikeDocument(firstLine)) {
      final json = (jsonDecode(trimmed) as Map).cast<String, Object?>();
      return Trace.fromJson(json);
    }
    // NDJSON.
    TraceHeader? header;
    final events = <TraceEvent>[];
    var lineNumber = 0;
    for (final line in const LineSplitter().convert(trimmed)) {
      lineNumber++;
      if (line.trim().isEmpty) continue;
      final Map<String, Object?> json;
      try {
        json = (jsonDecode(line) as Map).cast<String, Object?>();
      } on FormatException catch (e) {
        throw FormatException('NDJSON line $lineNumber: ${e.message}');
      } on TypeError {
        throw FormatException('NDJSON line $lineNumber: not a JSON object');
      }
      if (json.containsKey('format')) {
        // The header — or a repeat of it, which a resumed stream carries:
        // the first one wins, the repeats are skipped.
        if (header != null) continue;
        checkFormat(json);
        header = TraceHeader.fromJson(
          (json['session'] as Map).cast<String, Object?>(),
        );
        continue;
      }
      if (header == null) {
        throw const FormatException('NDJSON trace without a header line');
      }
      try {
        events.add(TraceEvent.fromJson(json));
      } on TypeError catch (e) {
        throw FormatException('NDJSON line $lineNumber: invalid event ($e)');
      }
    }
    if (header == null) {
      throw const FormatException('NDJSON trace without a header line');
    }
    return Trace(header: header, events: events);
  }

  /// A document is a single JSON object spanning the whole source; a
  /// header line is a complete JSON object on its own line followed by
  /// event lines. Pretty-printed documents have their first line end with
  /// `{`; compact ones contain `"events"`.
  static bool _looksLikeDocument(String firstLine) {
    final l = firstLine.trimRight();
    if (l == '{') return true;
    if (!l.endsWith('}')) return true;
    return l.contains('"events"');
  }

  /// Throws a [FormatException] unless [json] declares this format at a
  /// version this codec reads.
  static void checkFormat(Map<String, Object?> json) {
    final format = json['format'];
    if (format != traceFormatName) {
      throw FormatException(
        'Not a $traceFormatName document (format: $format)',
      );
    }
    final version = json['version'];
    if (version is! int || version > traceFormatVersion) {
      throw FormatException(
        'Unsupported $traceFormatName version $version '
        '(this reader supports up to $traceFormatVersion)',
      );
    }
  }
}
