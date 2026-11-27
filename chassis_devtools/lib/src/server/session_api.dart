import 'dart:convert';

import 'package:chassis_trace/chassis_trace.dart';

// The session query API — `/api/sessions/:id/{overview,events,dispatches,
// state,errors}` — as pure functions from a `SessionModel` and the query
// parameters to a response, JSON or compact text. The server wires them
// to HTTP; the tests call them directly.

/// A ready-to-send response.
class const ApiResponse({
  required final int status,
  required final String contentType,
  required final String body,
}) {
  /// A JSON body.
  factory ApiResponse.json(Object? body, {int status = 200}) => ApiResponse(
    status: status,
    contentType: 'application/json; charset=utf-8',
    body: jsonEncode(body),
  );

  /// A text body (a trailing newline is added).
  factory ApiResponse.text(String body, {int status = 200}) => ApiResponse(
    status: status,
    contentType: 'text/plain; charset=utf-8',
    body: '$body\n',
  );

  /// An error, as JSON or text.
  factory ApiResponse.error(
    String message, {
    required int status,
    required bool text,
  }) => text
      ? ApiResponse.text('error: $message', status: status)
      : ApiResponse.json({'error': message}, status: status);
}

/// A malformed query.
class const ApiError(final String message) implements Exception {
  @override
  String toString() => message;
}

int? _int(Map<String, String> query, String name) {
  final raw = query[name];
  if (raw == null || raw.isEmpty) return null;
  final value = int.tryParse(raw);
  if (value == null) throw ApiError('$name must be an integer, got "$raw"');
  return value;
}

bool _flag(Map<String, String> query, String name) {
  final raw = query[name];
  return raw == '1' || raw == 'true';
}

/// The parsed `events` query.
class const EventQuery({
  final int afterSeq = 0,
  final Set<TraceEventKind>? kinds,
  final VmSelector? vm,
  final int? dispatchId,
  final int? fromT,
  final int? toT,
  final int? limit,

  /// Long-poll: wait for events after [afterSeq].
  final bool follow = false,

  /// Long-poll: respond once this many milliseconds passed without a new
  /// event (after at least one).
  final int idleMs = 3000,

  /// Long-poll: respond no matter what after this many milliseconds.
  final int timeoutMs = 60000,
}) {
  /// Parses the query parameters (`afterSeq`, `kind=a,b`, `vm=Type[#id]`,
  /// `dispatchId`, `from`, `to`, `limit`, `follow`, `idle`, `timeout`).
  /// Throws an [ApiError] on a malformed value.
  factory EventQuery.parse(Map<String, String> query) {
    Set<TraceEventKind>? kinds;
    final rawKinds = query['kind'];
    if (rawKinds != null && rawKinds.isNotEmpty) {
      kinds = {};
      for (final name in rawKinds.split(',')) {
        try {
          kinds.add(TraceEventKind.parse(name.trim()));
        } on FormatException {
          throw ApiError(
            'unknown kind "$name" (one of ${TraceEventKind.values.map((k) => k.name).join(', ')})',
          );
        }
      }
    }
    VmSelector? vm;
    final rawVm = query['vm'];
    if (rawVm != null && rawVm.isNotEmpty) {
      try {
        vm = VmSelector.parse(rawVm);
      } on FormatException catch (e) {
        throw ApiError(e.message);
      }
    }
    final limit = _int(query, 'limit');
    if (limit != null && limit < 1) throw ApiError('limit must be positive');
    return EventQuery(
      afterSeq: _int(query, 'afterSeq') ?? 0,
      kinds: kinds,
      vm: vm,
      dispatchId: _int(query, 'dispatchId'),
      fromT: _int(query, 'from'),
      toT: _int(query, 'to'),
      limit: limit,
      follow: _flag(query, 'follow'),
      idleMs: _int(query, 'idle') ?? 3000,
      timeoutMs: _int(query, 'timeout') ?? 60000,
    );
  }

  /// Runs the query against [model].
  EventPage run(SessionModel model) => eventsWhere(
    model,
    afterSeq: afterSeq,
    kinds: kinds,
    vm: vm,
    dispatchId: dispatchId,
    fromT: fromT,
    toT: toT,
    limit: limit,
  );
}

/// `GET /api/sessions/:id/overview`.
ApiResponse overviewResponse(SessionModel model, {required bool text}) {
  final overview = overviewOf(model);
  return text
      ? ApiResponse.text(renderOverview(overview))
      : ApiResponse.json(overview.toJson());
}

/// `GET /api/sessions/:id/events` — the page for an already parsed query
/// (the server handles `follow` before calling this).
ApiResponse eventsResponse(
  SessionModel model,
  EventQuery query, {
  required bool text,
  bool live = false,
}) {
  final page = query.run(model);
  if (text) return ApiResponse.text(renderEvents(model, page));
  return ApiResponse.json({
    'sessionId': model.header.id,
    'live': live,
    'lastSeq': model.lastSeq,
    ...page.toJson(),
  });
}

/// `GET /api/sessions/:id/dispatches/:dispatchId`.
ApiResponse dispatchResponse(
  SessionModel model,
  String rawId, {
  required bool text,
}) {
  final id = int.tryParse(rawId);
  if (id == null) {
    return ApiResponse.error(
      'dispatchId must be an integer, got "$rawId"',
      status: 400,
      text: text,
    );
  }
  final chain = chainOf(model, id);
  if (chain == null) {
    return ApiResponse.error('unknown dispatch #$id', status: 404, text: text);
  }
  return text
      ? ApiResponse.text(renderChain(model, chain))
      : ApiResponse.json(chain.toJson());
}

/// `GET /api/sessions/:id/state?vm=&seq=|t=&diff=1`.
ApiResponse stateResponse(
  SessionModel model,
  Map<String, String> query, {
  required bool text,
}) {
  final rawVm = query['vm'];
  if (rawVm == null || rawVm.isEmpty) {
    return ApiResponse.error(
      'vm is required (Type or Type#id)',
      status: 400,
      text: text,
    );
  }
  final VmSelector vm;
  final int? seq;
  final int? t;
  try {
    vm = VmSelector.parse(rawVm);
    seq = _int(query, 'seq');
    t = _int(query, 't');
  } on FormatException catch (e) {
    return ApiResponse.error(e.message, status: 400, text: text);
  } on ApiError catch (e) {
    return ApiResponse.error(e.message, status: 400, text: text);
  }
  final state = stateOf(
    model,
    vm,
    atSeq: seq,
    atT: t,
    withDiff: _flag(query, 'diff'),
  );
  if (state == null) {
    final known = model.tracks.keys.join(', ');
    return ApiResponse.error(
      'unknown ViewModel $vm'
      '${known.isEmpty ? '' : ' (known: $known)'}',
      status: 404,
      text: text,
    );
  }
  return text
      ? ApiResponse.text(renderState(state))
      : ApiResponse.json(state.toJson());
}

/// `GET /api/sessions/:id/errors?afterSeq=`.
ApiResponse errorsResponse(
  SessionModel model,
  Map<String, String> query, {
  required bool text,
}) {
  final int afterSeq;
  try {
    afterSeq = _int(query, 'afterSeq') ?? 0;
  } on ApiError catch (e) {
    return ApiResponse.error(e.message, status: 400, text: text);
  }
  final errors = errorsOf(model, afterSeq: afterSeq);
  if (text) return ApiResponse.text(renderErrors(model, errors));
  return ApiResponse.json({
    'errors': [for (final e in errors) e.toJson()],
    'nextAfterSeq': model.lastSeq,
  });
}

/// Whether the client prefers text: `Accept: text/plain` or `?format=text`.
bool wantsText(String? accept, Map<String, String> query) {
  final format = query['format'];
  if (format == 'text') return true;
  if (format == 'json') return false;
  return accept != null && accept.contains('text/plain');
}
