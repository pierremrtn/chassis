import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/src/server/session_summary.dart';

/// Default address of the viewer server.
const String defaultServerUrl = 'http://127.0.0.1:9137';

/// Environment variable overriding [defaultServerUrl].
const String serverUrlVariable = 'CHASSIS_VIEWER_URL';

/// Why a query could not be answered — carries the CLI exit code.
class const QueryFailure(final int exitCode, final String message)
    implements Exception {
  @override
  String toString() => message;
}

/// Exit codes of `dart run chassis_devtools:query`.
abstract final class QueryExit {
  static const int ok = 0;

  /// Bad arguments, or a command that needs what the source cannot give.
  static const int usage = 1;

  /// No viewer server at the address.
  static const int noServer = 2;

  /// Unknown or ambiguous session.
  static const int noSession = 3;

  /// The trace file cannot be read.
  static const int badFile = 4;
}

/// A reply of the server: status, and the body as text.
class const ServerReply({
  required final int status,
  required final String body,
  required final String contentType,
}) {
  bool get ok => status >= 200 && status < 300;

  /// The `error` message of a JSON error body, or the body itself.
  String get errorMessage {
    try {
      final json = jsonDecode(body);
      if (json is Map && json['error'] is String) {
        return json['error'] as String;
      }
    } on FormatException {
      // A text body.
    }
    return body.trim().replaceFirst(RegExp(r'^error: '), '');
  }
}

/// The HTTP side of the CLI: the session list, the query routes, marks,
/// the static map — against one viewer server.
class QueryClient({required final Uri server, final HttpClient? httpClient}) {
  late final HttpClient _client = httpClient ?? HttpClient();

  /// `GET /api/sessions`.
  Future<List<SessionSummary>> sessions() async {
    final reply = await get('/api/sessions');
    if (!reply.ok) {
      throw QueryFailure(
        QueryExit.noServer,
        'server error: ${reply.errorMessage}',
      );
    }
    final list = jsonDecode(reply.body) as List;
    return [for (final json in list) _summaryFromJson((json as Map).cast())];
  }

  /// `GET /api/sessions/:id` — the whole trace, as JSON text.
  Future<String> trace(String sessionId) async {
    final reply = await get('/api/sessions/${Uri.encodeComponent(sessionId)}');
    if (!reply.ok) {
      throw QueryFailure(QueryExit.noSession, reply.errorMessage);
    }
    return reply.body;
  }

  /// `GET /api/map`, or null when the server has none.
  Future<String?> map() async {
    final reply = await get('/api/map');
    return reply.ok ? reply.body : null;
  }

  /// A query route of a session, as text or JSON.
  Future<ServerReply> query(
    String sessionId,
    String route, {
    Map<String, String> params = const {},
    required bool text,
  }) => get(
    '/api/sessions/${Uri.encodeComponent(sessionId)}/$route',
    params: params,
    accept: text ? 'text/plain' : 'application/json',
  );

  /// `POST /api/sessions/:id/marks`.
  Future<ServerReply> mark(
    String sessionId,
    String label, {
    required bool text,
  }) => send(
    'POST',
    '/api/sessions/${Uri.encodeComponent(sessionId)}/marks',
    body: jsonEncode({'label': label}),
    accept: text ? 'text/plain' : 'application/json',
  );

  /// A GET against the server.
  Future<ServerReply> get(
    String path, {
    Map<String, String> params = const {},
    String accept = 'application/json',
  }) => send('GET', path, params: params, accept: accept);

  /// Any request against the server. A connection failure is a
  /// [QueryFailure] with [QueryExit.noServer].
  Future<ServerReply> send(
    String method,
    String path, {
    Map<String, String> params = const {},
    String? body,
    String accept = 'application/json',
  }) async {
    final url = server
        .resolve(path)
        .replace(queryParameters: params.isEmpty ? null : params);
    try {
      final request = await _client.openUrl(method, url);
      request.headers.set(HttpHeaders.acceptHeader, accept);
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(body);
      }
      final response = await request.close();
      final text = await utf8.decodeStream(response);
      return ServerReply(
        status: response.statusCode,
        body: text,
        contentType: response.headers.contentType?.mimeType ?? '',
      );
    } on SocketException catch (e) {
      throw QueryFailure(
        QueryExit.noServer,
        'no viewer server at $server (${e.osError?.message ?? e.message})\n'
        'start one with: dart run chassis_devtools:viewer',
      );
    } on HttpException catch (e) {
      throw QueryFailure(
        QueryExit.noServer,
        'no viewer server at $server ($e)',
      );
    }
  }

  void close() => _client.close();
}

SessionSummary _summaryFromJson(Map<String, Object?> json) => SessionSummary(
  id: json['id'] as String,
  source: json['source'] as String? ?? 'live',
  live: json['live'] == true,
  app: json['app'] as String?,
  environment: json['environment'] as String?,
  device: json['device'] as String?,
  platform: json['platform'] as String?,
  startedAt: DateTime.parse(json['startedAt'] as String),
  endedAt: json['endedAt'] == null
      ? null
      : DateTime.parse(json['endedAt'] as String),
  eventCount: (json['eventCount'] as num?)?.toInt() ?? 0,
  durationUs: (json['durationUs'] as num?)?.toInt() ?? 0,
  fileName: json['fileName'] as String?,
  path: json['path'] as String?,
);

/// Picks the session to query: [requested] when given (exact id), else the
/// single connected live session, else the most recent session. Throws a
/// [QueryFailure] listing the candidates when the choice is ambiguous or
/// impossible.
SessionSummary resolveSession(
  List<SessionSummary> sessions,
  String? requested,
) {
  if (sessions.isEmpty) {
    throw const QueryFailure(
      QueryExit.noSession,
      'no sessions: run the app with a LiveSink, or pass --file <trace>',
    );
  }
  if (requested != null) {
    for (final s in sessions) {
      if (s.id == requested) return s;
    }
    throw QueryFailure(
      QueryExit.noSession,
      'unknown session "$requested"; known:\n${_listIds(sessions)}',
    );
  }
  final connected = sessions.where((s) => s.live).toList();
  if (connected.length == 1) return connected.single;
  if (connected.length > 1) {
    throw QueryFailure(
      QueryExit.noSession,
      '${connected.length} apps are connected; pick one with --session:\n'
      '${_listIds(connected)}',
    );
  }
  final sorted = [...sessions]
    ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  return sorted.first;
}

String _listIds(List<SessionSummary> sessions) => [
  for (final s in sessions)
    '  ${s.id}  ${s.app ?? ''} ${s.live ? '(live)' : ''}'.trimRight(),
].join('\n');
