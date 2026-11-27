import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:chassis_devtools/src/server/marks.dart';
import 'package:chassis_devtools/src/server/embedded_ui.dart';
import 'package:chassis_devtools/src/server/session_api.dart';
import 'package:chassis_devtools/src/server/session_summary.dart';
import 'package:chassis_devtools/src/server/trace_store.dart';
import 'package:chassis_devtools/src/sinks/ndjson_writer.dart';
import 'package:chassis_trace/chassis_trace.dart';
import 'package:path/path.dart' as p;

/// Version of the viewer protocol spoken on `/ws/viewer`.
const int viewerProtocolVersion = 1;

/// Version of this package, reported by `/api/health`. Kept in sync with
/// `pubspec.yaml` by hand.
const String chassisDevtoolsVersion = '0.1.0';

/// The local server behind `dart run chassis_devtools:viewer`.
///
/// - serves the viewer UI (a static build) on `/`;
/// - accepts apps on `/ws/app` (NDJSON frames from a `LiveSink`), holds
///   each live session in memory, persists it to the recordings directory
///   as it arrives, and relays it to browsers;
/// - serves browsers on `/ws/viewer` (JSON messages: `subscribe` to a
///   session, receive `events` batches and list changes) and over REST
///   (`/api/sessions`, `/api/sessions/:id`, `/api/map`, `/api/health`);
/// - answers the session queries of `dart run chassis_devtools:query` —
///   `/api/sessions/:id/{overview,events,dispatches/:n,state,errors,marks}`
///   — as JSON, or as compact text with `Accept: text/plain`; `events`
///   long-polls with `follow=1`.
///
/// Everything stays on the machine: it binds to loopback by default.
class DevtoolsServer {
  DevtoolsServer({
    required this.store,
    this.uiDirectory,
    this.persist = true,
    this.mapFile,
    this.bundledUi = embeddedUi,
    this.broadcastLatency = const Duration(milliseconds: 25),
  });

  /// Recorded traces (listing, persistence of live sessions).
  final TraceStore store;

  /// The built viewer (`index.html` + `assets/`). When null or without an
  /// `index.html`, a placeholder page is served and the API still works.
  final Directory? uiDirectory;

  /// Whether live sessions are written to the recordings directory.
  final bool persist;

  /// A static map (`map.json` from `chassis_builder`) served on `/api/map`.
  final File? mapFile;

  /// Distribution assets. Empty in source development, embedded by the
  /// package preparation command. An explicit [uiDirectory] takes priority.
  final Map<String, String> bundledUi;

  /// How long events coalesce before a batch is pushed to browsers.
  final Duration broadcastLatency;

  HttpServer? _http;
  final Map<String, _LiveSession> _live = {};
  final Set<_ViewerClient> _viewers = {};
  Future<void> _pruning = Future<void>.value();

  /// The bound address, once started.
  Uri get url {
    final server = _http;
    if (server == null) throw StateError('server not started');
    final host = server.address.isLoopback
        ? '127.0.0.1'
        : server.address.address;
    return Uri.parse('http://$host:${server.port}/');
  }

  /// The bound port, once started.
  int get port => _http!.port;

  /// Live sessions held in memory, newest first.
  List<SessionSummary> get liveSessions {
    final list = [for (final s in _live.values) s.summary];
    list.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return list;
  }

  /// Binds and starts serving. [port] 0 picks a free port.
  Future<void> start({String host = '127.0.0.1', int port = 9137}) async {
    if (_http != null) throw StateError('server already started');
    final server = await HttpServer.bind(host, port);
    _http = server;
    _schedulePrune();
    await _pruning;
    server.listen((request) {
      _handle(request).catchError((Object error, StackTrace stack) {
        stderr.writeln('[chassis_devtools] ${request.uri}: $error\n$stack');
        try {
          request.response
            ..statusCode = HttpStatus.internalServerError
            ..close();
        } catch (_) {}
      });
    }, onError: (Object error) => stderr.writeln('[chassis_devtools] $error'));
  }

  /// Closes every socket, flushes recordings, and stops listening.
  Future<void> stop() async {
    final server = _http;
    if (server == null) return;
    _http = null;
    for (final viewer in _viewers.toList()) {
      await viewer.socket.close();
    }
    _viewers.clear();
    for (final session in _live.values.toList()) {
      await session.socket?.close();
      await session.writer?.close();
    }
    await server.close(force: true);
    await _pruning;
  }

  // ── Routing ─────────────────────────────────────────────────────────────

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    if (WebSocketTransformer.isUpgradeRequest(request)) {
      switch (path) {
        case '/ws/app':
          final socket = await WebSocketTransformer.upgrade(request);
          _handleApp(socket);
          return;
        case '/ws/viewer':
          final socket = await WebSocketTransformer.upgrade(request);
          _handleViewer(socket);
          return;
        default:
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
      }
    }
    if (path.startsWith('/api/')) {
      await _handleApi(request);
      return;
    }
    await _serveStatic(request);
  }

  Future<void> _handleApi(HttpRequest request) async {
    final response = request.response;
    response.headers.set('Access-Control-Allow-Origin', '*');
    response.headers.set('Cache-Control', 'no-store');
    if (request.method == 'OPTIONS') {
      response.headers.set(
        'Access-Control-Allow-Methods',
        'GET, POST, DELETE, OPTIONS',
      );
      response.headers.set('Access-Control-Allow-Headers', '*');
      await response.close();
      return;
    }
    final segments = request.uri.pathSegments; // ['api', ...]
    switch (segments) {
      case ['api', 'health']:
        _json(response, {
          'ok': true,
          'version': chassisDevtoolsVersion,
          'protocol': viewerProtocolVersion,
          'liveSessions': _live.values.where((s) => s.connected).length,
          'recordings': store.directory?.path,
          'persist': persist && store.directory != null,
          'retention': store.policy,
        });
      case ['api', 'sessions'] when request.method == 'DELETE':
        _json(response, {'deleted': await _deleteRecordings()});
      case ['api', 'sessions']:
        final files = await store.list(exclude: _listedPaths);
        _json(response, [
          for (final s in liveSessions) s.toJson(),
          for (final s in files) s.toJson(),
        ]);
      case ['api', 'sessions', final id, ...final rest] when rest.isNotEmpty:
        await _handleSessionQuery(request, id, rest);
      case ['api', 'sessions', final id] when request.method == 'DELETE':
        if (_live[id]?.connected ?? false) {
          _json(response, {'error': 'session $id is live'}, status: 409);
          return;
        }
        if (!await _deleteRecording(id)) {
          _json(response, {'error': 'unknown session $id'}, status: 404);
          return;
        }
        _json(response, {'deleted': 1});
      case ['api', 'sessions', final id]:
        final live = _live[id];
        if (live != null) {
          response.headers.contentType = ContentType.json;
          response.write(TraceCodec.encodeJson(live.trace));
          await response.close();
          return;
        }
        final file = await store.fileById(id);
        if (file == null || !await file.exists()) {
          _json(response, {'error': 'unknown session $id'}, status: 404);
          return;
        }
        response.headers.contentType = ContentType.parse(
          TraceStore.contentTypeFor(file.path),
        );
        await response.addStream(file.openRead());
        await response.close();
      case ['api', 'map']:
        final map = mapFile;
        if (map == null || !await map.exists()) {
          _json(response, {'error': 'no static map configured'}, status: 404);
          return;
        }
        response.headers.contentType = ContentType.json;
        await response.addStream(map.openRead());
        await response.close();
      default:
        _json(response, {'error': 'not found'}, status: 404);
    }
  }

  // ── Recordings ──────────────────────────────────────────────────────────

  /// Files already represented by an in-memory session, including ended
  /// sessions: listing them again as files would duplicate the recording.
  Set<String> get _listedPaths => {
    for (final s in _live.values)
      if (s.file != null) ...[s.file!.path, s.file!.absolute.path],
  };

  /// Protect connected sessions and their final pending writes only.
  Set<String> get _writingPaths => {
    for (final s in _live.values)
      if (s.file != null && (s.connected || s.pendingFlushes > 0)) ...[
        s.file!.path,
        s.file!.absolute.path,
      ],
  };

  void _schedulePrune() {
    if (_http == null) return;
    _pruning = _pruning
        .then((_) async {
          final deleted = await store.prune(exclude: _writingPaths);
          if (deleted == 0) return;
          // A pruned file must also disappear from the in-memory listing and
          // query cache. Connected sessions cannot open during this operation.
          for (final session in _live.values.toList()) {
            final file = session.file;
            if (session.connected ||
                session.pendingFlushes > 0 ||
                file == null) {
              continue;
            }
            if (!file.existsSync()) {
              _live.remove(session.header.id);
              await session.writer?.close();
            }
          }
          _fileModels.clear();
          _broadcastAll({'type': 'sessions'});
        })
        .catchError((Object error, StackTrace stack) {
          stderr.writeln(
            '[chassis_devtools] pruning recordings: $error\n$stack',
          );
        });
  }

  /// Deletes one recording — an ended session still in memory, or a file —
  /// with its marks. False when there is none.
  Future<bool> _deleteRecording(String id) async {
    final ended = _live.remove(id);
    if (ended != null) {
      await ended.writer?.close();
      if (ended.file != null) await store.delete(ended.file!);
    } else {
      final file = await store.fileById(id);
      if (file == null || !await store.delete(file)) return false;
      _fileModels.remove(file.path);
    }
    _broadcastAll({'type': 'sessions'});
    return true;
  }

  /// Deletes every recording but the live sessions'. Returns the count.
  Future<int> _deleteRecordings() async {
    var deleted = 0;
    for (final session in _live.values.where((s) => !s.connected).toList()) {
      _live.remove(session.header.id);
      await session.writer?.close();
      if (session.file != null) await store.delete(session.file!);
      deleted++;
    }
    deleted += await store.deleteAll(exclude: _writingPaths);
    _fileModels.clear();
    _broadcastAll({'type': 'sessions'});
    return deleted;
  }

  // ── Session queries ─────────────────────────────────────────────────────

  /// The model of a session — live (kept up to date as events arrive) or a
  /// file (built on first use, cached by modification time and size).
  Future<SessionModel?> modelById(String id) async {
    final live = _live[id];
    if (live != null) return live.model;
    final file = await store.fileById(id);
    if (file == null || !await file.exists()) return null;
    final stat = await file.stat();
    final cached = _fileModels[file.path];
    if (cached != null &&
        cached.modified == stat.modified &&
        cached.size == stat.size) {
      return cached.model;
    }
    try {
      final trace = TraceCodec.decode(await file.readAsString());
      final model = SessionModel.build(trace);
      _fileModels[file.path] = _CachedModel(
        model: model,
        modified: stat.modified,
        size: stat.size,
      );
      return model;
    } on FormatException {
      return null;
    }
  }

  /// The marks of a session: in memory for a live session, from the
  /// sidecar for a file.
  Future<List<Mark>?> marksById(String id) async {
    final live = _live[id];
    if (live != null) return live.marks;
    final file = await store.fileById(id);
    if (file == null || !await file.exists()) return null;
    return MarkStore.read(file);
  }

  Future<void> _handleSessionQuery(
    HttpRequest request,
    String id,
    List<String> rest,
  ) async {
    final response = request.response;
    final query = request.uri.queryParameters;
    final text = wantsText(request.headers.value('accept'), query);
    void send(ApiResponse api) {
      response.statusCode = api.status;
      response.headers.contentType = ContentType.parse(api.contentType);
      // Bytes, not `write`: the body carries non-Latin-1 characters
      // (`→`, `·`) whatever the declared charset.
      response.add(utf8.encode(api.body));
      response.close();
    }

    if (rest case ['marks']) {
      if (request.method == 'POST') {
        final Map<String, Object?> body;
        try {
          final raw = await utf8.decodeStream(request);
          body = raw.trim().isEmpty
              ? const {}
              : (jsonDecode(raw) as Map).cast<String, Object?>();
        } catch (_) {
          send(
            ApiResponse.error(
              'body must be a JSON object',
              status: 400,
              text: text,
            ),
          );
          return;
        }
        final label = (body['label'] ?? query['label'] ?? '').toString();
        final mark = await _placeMark(id, label);
        if (mark == null) {
          send(
            ApiResponse.error('unknown session $id', status: 404, text: text),
          );
          return;
        }
        send(
          text
              ? ApiResponse.text(
                  'mark #${mark.seq} +${formatClockShort(mark.t)} ${mark.label}'
                      .trimRight(),
                )
              : ApiResponse.json(mark.toJson()),
        );
        return;
      }
      final marks = await marksById(id);
      if (marks == null) {
        send(ApiResponse.error('unknown session $id', status: 404, text: text));
        return;
      }
      send(
        text
            ? ApiResponse.text(
                marks.isEmpty
                    ? '(no marks)'
                    : [
                        for (final m in marks)
                          'mark #${m.seq} +${formatClockShort(m.t)} ${m.label}'
                              .trimRight(),
                      ].join('\n'),
              )
            : ApiResponse.json([for (final m in marks) m.toJson()]),
      );
      return;
    }

    final model = await modelById(id);
    if (model == null) {
      send(ApiResponse.error('unknown session $id', status: 404, text: text));
      return;
    }
    switch (rest) {
      case ['overview']:
        send(overviewResponse(model, text: text));
      case ['events']:
        final EventQuery q;
        try {
          q = EventQuery.parse(query);
        } on ApiError catch (e) {
          send(ApiResponse.error(e.message, status: 400, text: text));
          return;
        }
        final live = _live[id];
        if (q.follow && live != null) await _follow(live, q);
        send(
          eventsResponse(model, q, text: text, live: live?.connected ?? false),
        );
      case ['dispatches', final dispatchId]:
        send(dispatchResponse(model, dispatchId, text: text));
      case ['state']:
        send(stateResponse(model, query, text: text));
      case ['errors']:
        send(errorsResponse(model, query, text: text));
      default:
        send(ApiResponse.error('not found', status: 404, text: text));
    }
  }

  /// Long-poll: returns once [EventQuery.idleMs] passed without a new
  /// event on the session (after at least one event past the cursor), or
  /// at [EventQuery.timeoutMs], or when the app disconnects.
  Future<void> _follow(_LiveSession session, EventQuery q) async {
    final deadline = DateTime.now().add(Duration(milliseconds: q.timeoutMs));
    final idle = Duration(milliseconds: q.idleMs);
    while (session.connected) {
      final remaining = deadline.difference(DateTime.now());
      if (remaining <= Duration.zero) return;
      final hasEvents = q.run(session.model).events.isNotEmpty;
      final wait = hasEvents && idle < remaining ? idle : remaining;
      final changed = await Future.any<bool>([
        session.changes.first.then((_) => true),
        Future<void>.delayed(wait).then((_) => false),
      ]);
      // The wait elapsed: idle with events, or the deadline.
      if (!changed) return;
    }
  }

  Future<Mark?> _placeMark(String id, String label) async {
    final now = DateTime.now().toUtc();
    final live = _live[id];
    if (live != null) {
      final model = live.model;
      final t = live.connected
          ? now.difference(model.header.startedAt).inMicroseconds
          : model.endT;
      final mark = Mark(
        seq: model.lastSeq,
        t: t < model.endT ? model.endT : t,
        label: label,
        at: now,
      );
      live.marks.add(mark);
      final file = live.file;
      if (file != null) MarkStore.write(file, live.marks);
      return mark;
    }
    final file = await store.fileById(id);
    if (file == null || !await file.exists()) return null;
    final model = await modelById(id);
    if (model == null) return null;
    final marks = [...MarkStore.read(file)];
    final mark = Mark(seq: model.lastSeq, t: model.endT, label: label, at: now);
    marks.add(mark);
    MarkStore.write(file, marks);
    return mark;
  }

  final Map<String, _CachedModel> _fileModels = {};

  void _json(HttpResponse response, Object? body, {int status = 200}) {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    response.close();
  }

  // ── Static UI ───────────────────────────────────────────────────────────

  static const Map<String, String> _mimeTypes = {
    '.html': 'text/html; charset=utf-8',
    '.js': 'text/javascript; charset=utf-8',
    '.mjs': 'text/javascript; charset=utf-8',
    '.css': 'text/css; charset=utf-8',
    '.json': 'application/json',
    '.svg': 'image/svg+xml',
    '.png': 'image/png',
    '.ico': 'image/x-icon',
    '.woff': 'font/woff',
    '.woff2': 'font/woff2',
    '.ttf': 'font/ttf',
    '.map': 'application/json',
    '.txt': 'text/plain; charset=utf-8',
    '.wasm': 'application/wasm',
  };

  Future<void> _serveStatic(HttpRequest request) async {
    final response = request.response;
    final dir = uiDirectory;
    if (dir == null || !await File(p.join(dir.path, 'index.html')).exists()) {
      if (bundledUi.isNotEmpty) {
        final path = request.uri.path == '/' ? '/index.html' : request.uri.path;
        final key = bundledUi.containsKey(path)
            ? path
            : path.startsWith('/assets/')
            ? null
            : '/index.html';
        final encoded = key == null ? null : bundledUi[key];
        if (encoded == null) {
          response.statusCode = HttpStatus.notFound;
        } else {
          response.headers.set(
            HttpHeaders.contentTypeHeader,
            _mimeTypes[p.extension(key!)] ?? 'application/octet-stream',
          );
          response.headers.set(
            HttpHeaders.cacheControlHeader,
            key.startsWith('/assets/')
                ? 'public, max-age=31536000, immutable'
                : 'no-cache',
          );
          response.add(gzip.decode(base64Decode(encoded)));
        }
        await response.close();
        return;
      }
      response.headers.contentType = ContentType.html;
      response.write(_placeholderPage);
      await response.close();
      return;
    }
    var relative = Uri.decodeComponent(request.uri.path);
    if (relative == '/' || relative.isEmpty) relative = '/index.html';
    // Keep the request inside the UI directory.
    final normalized = p.normalize(relative);
    if (normalized.contains('..')) {
      response.statusCode = HttpStatus.forbidden;
      await response.close();
      return;
    }
    var file = File(p.join(dir.path, normalized.substring(1)));
    if (!await file.exists()) {
      // SPA fallback for client-side routes.
      file = File(p.join(dir.path, 'index.html'));
      if (!await file.exists()) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
    }
    final ext = p.extension(file.path);
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      _mimeTypes[ext] ?? 'application/octet-stream',
    );
    final hashed = normalized.startsWith('/assets/');
    response.headers.set(
      HttpHeaders.cacheControlHeader,
      hashed ? 'public, max-age=31536000, immutable' : 'no-cache',
    );
    await response.addStream(file.openRead());
    await response.close();
  }

  static const String _placeholderPage = '''
<!doctype html>
<html><head><meta charset="utf-8"><title>chassis viewer</title>
<style>body{font:15px/1.5 system-ui,sans-serif;background:#0f1117;color:#d6d9e0;max-width:40rem;margin:4rem auto;padding:0 1rem}code{font-family:ui-monospace,monospace;color:#8fd3ff}</style>
</head><body>
<h1>chassis viewer</h1>
<p>The server is running, but the viewer UI is not built. From the chassis repository:</p>
<pre><code>cd viewer &amp;&amp; npm install &amp;&amp; npm run build</code></pre>
<p>The build lands in <code>chassis_devtools/ui/</code>; restart <code>dart run chassis_devtools:viewer</code>.</p>
<p>The API is live meanwhile: <a href="/api/sessions">/api/sessions</a>, <a href="/api/health">/api/health</a>.</p>
</body></html>
''';

  // ── App socket: NDJSON in ───────────────────────────────────────────────

  void _handleApp(WebSocket socket) {
    _LiveSession? session;
    socket
        .asyncMap<void>((Object? data) async {
          if (data is! String) return;
          for (final line in const LineSplitter().convert(data)) {
            if (line.trim().isEmpty) continue;
            final Map<String, Object?> json;
            try {
              json = (jsonDecode(line) as Map).cast<String, Object?>();
            } catch (_) {
              continue; // not JSON: ignore the line, keep the socket
            }
            if (json.containsKey('format')) {
              try {
                TraceCodec.checkFormat(json);
              } on FormatException catch (e) {
                socket.close(WebSocketStatus.unsupportedData, e.message);
                return;
              }
              final header = TraceHeader.fromJson(
                (json['session'] as Map).cast<String, Object?>(),
              );
              session = await _openSession(header, socket);
              continue;
            }
            final current = session;
            if (current == null) continue; // events before a header: dropped
            final TraceEvent event;
            try {
              event = TraceEvent.fromJson(json);
            } catch (_) {
              continue;
            }
            if (event.seq <= current.lastSeq) continue; // resumed duplicate
            current.append(event);
            _scheduleBroadcast(current);
          }
        })
        .listen(
          (_) {},
          onDone: () => _closeSession(session, socket),
          onError: (Object _) => _closeSession(session, socket),
          cancelOnError: true,
        );
  }

  Future<_LiveSession> _openSession(
    TraceHeader header,
    WebSocket socket,
  ) async {
    // Reconnection must not race deletion of its old file. Check and
    // register without yielding once all scheduled prunes have finished.
    Future<void> pending;
    do {
      pending = _pruning;
      await pending;
    } while (!identical(pending, _pruning));

    final existing = _live[header.id];
    if (existing != null) {
      // The app reconnected: resume the same session.
      existing.socket = socket;
      existing.connected = true;
      existing.endedAt = null;
      _broadcastAll({'type': 'sessions'});
      return existing;
    }
    final session = _LiveSession(header: header, socket: socket);
    if (persist && store.directory != null) {
      final file = store.fileFor(header);
      session.file = file;
      // The file may already exist: the app outlived a previous viewer
      // process and reconnected. Resume it — its events are the session's
      // history, and the header is already on disk.
      final restored = _restoreRecording(file);
      session.writer = NdjsonWriter(file: file);
      if (restored != null) {
        session.restore(restored);
      } else {
        session.writer!.writeLine(TraceCodec.encodeHeaderLine(header));
      }
    }
    _live[header.id] = session;
    _broadcastAll({
      'type': 'session-started',
      'session': session.summary.toJson(),
    });
    _broadcastAll({'type': 'sessions'});
    // Every new recording makes room under the retention policy.
    if (persist) _schedulePrune();
    return session;
  }

  /// The events of an existing recording, null when there is none (or it
  /// cannot be read — the session then starts a fresh header in the file;
  /// readers skip repeated header lines).
  List<TraceEvent>? _restoreRecording(File file) {
    if (!file.existsSync()) return null;
    try {
      return TraceCodec.decode(file.readAsStringSync()).events;
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  void _closeSession(_LiveSession? session, WebSocket socket) {
    if (session == null || !identical(session.socket, socket)) return;
    session.socket = null;
    session.connected = false;
    session.endedAt = DateTime.now().toUtc();
    session.notifyDisconnected();
    _flushBroadcast(session);
    session.pendingFlushes++;
    unawaited(() async {
      try {
        await session.writer?.flush();
      } catch (error, stack) {
        stderr.writeln('[chassis_devtools] flushing recording: $error\n$stack');
      } finally {
        session.pendingFlushes--;
        if (!session.connected &&
            session.pendingFlushes == 0 &&
            session.events.isEmpty &&
            identical(_live[session.header.id], session)) {
          _live.remove(session.header.id);
          _broadcastAll({'type': 'sessions'});
        }
        // Ended sessions are eligible only after their final events have
        // reached disk. A reconnected session remains protected.
        if (persist) _schedulePrune();
      }
    }());
    _broadcastAll({'type': 'session-ended', 'sessionId': session.header.id});
    _broadcastAll({'type': 'sessions'});
  }

  void _scheduleBroadcast(_LiveSession session) {
    session.broadcastTimer ??= Timer(broadcastLatency, () {
      session.broadcastTimer = null;
      _flushBroadcast(session);
    });
  }

  void _flushBroadcast(_LiveSession session) {
    session.broadcastTimer?.cancel();
    session.broadcastTimer = null;
    if (session.pendingBroadcast.isEmpty) return;
    final batch = [for (final e in session.pendingBroadcast) e.toJson()];
    session.pendingBroadcast.clear();
    final message = jsonEncode({
      'type': 'events',
      'sessionId': session.header.id,
      'events': batch,
    });
    for (final viewer in _viewers) {
      if (viewer.subscriptions.contains(session.header.id)) {
        viewer.send(message);
      }
    }
  }

  // ── Viewer socket: JSON protocol ───────────────────────────────────────

  void _handleViewer(WebSocket socket) {
    final client = _ViewerClient(socket);
    _viewers.add(client);
    client.send(
      jsonEncode({'type': 'hello', 'protocol': viewerProtocolVersion}),
    );
    socket.listen(
      (Object? data) {
        if (data is! String) return;
        final Map<String, Object?> json;
        try {
          json = (jsonDecode(data) as Map).cast<String, Object?>();
        } catch (_) {
          return;
        }
        switch (json['type']) {
          case 'subscribe':
            final id = json['sessionId'];
            if (id is! String) return;
            final afterSeq = (json['afterSeq'] as num?)?.toInt() ?? 0;
            final session = _live[id];
            if (session == null) {
              client.send(
                jsonEncode({
                  'type': 'error',
                  'sessionId': id,
                  'message': 'unknown live session $id',
                }),
              );
              return;
            }
            client.subscriptions.add(id);
            client.send(
              jsonEncode({
                'type': 'session',
                'sessionId': id,
                'live': session.connected,
                'header': session.header.toJson(),
                'eventCount': session.events.length,
              }),
            );
            final backlog = [
              for (final e in session.events)
                if (e.seq > afterSeq) e.toJson(),
            ];
            // Chunked so a long backlog does not become one giant frame.
            for (var i = 0; i < backlog.length; i += 2000) {
              client.send(
                jsonEncode({
                  'type': 'events',
                  'sessionId': id,
                  'events': backlog.sublist(
                    i,
                    i + 2000 > backlog.length ? backlog.length : i + 2000,
                  ),
                }),
              );
            }
          case 'unsubscribe':
            final id = json['sessionId'];
            if (id is String) client.subscriptions.remove(id);
          case 'ping':
            client.send(jsonEncode({'type': 'pong'}));
        }
      },
      onDone: () => _viewers.remove(client),
      onError: (Object _) => _viewers.remove(client),
      cancelOnError: true,
    );
  }

  void _broadcastAll(Map<String, Object?> message) {
    final encoded = jsonEncode(message);
    for (final viewer in _viewers) {
      viewer.send(encoded);
    }
  }
}

class _LiveSession {
  _LiveSession({required this.header, required this.socket})
    : model = SessionModel(header);

  final TraceHeader header;
  final List<TraceEvent> events = [];
  final List<TraceEvent> pendingBroadcast = [];

  /// The derived model, applied as events arrive (what the query routes
  /// read).
  final SessionModel model;

  /// Marks placed on this session (mirrored to the sidecar when
  /// persisted).
  final List<Mark> marks = [];

  /// Fires on every appended event and on disconnection (long-polls wait
  /// on it).
  final StreamController<void> _changes = StreamController.broadcast();
  Stream<void> get changes => _changes.stream;
  int lastSeq = 0;
  bool connected = true;
  int pendingFlushes = 0;
  DateTime? endedAt;
  WebSocket? socket;
  File? file;
  NdjsonWriter? writer;
  Timer? broadcastTimer;

  void append(TraceEvent event) {
    events.add(event);
    lastSeq = event.seq;
    model.apply([event]);
    pendingBroadcast.add(event);
    writer?.writeLine(TraceCodec.encodeEventLine(event));
    _changes.add(null);
  }

  /// Seeds the session with events already on disk (a resumed recording):
  /// part of the history, neither broadcast nor written again.
  void restore(List<TraceEvent> restored) {
    events.addAll(restored);
    if (restored.isNotEmpty) lastSeq = restored.last.seq;
    model.apply(restored);
    if (file != null) marks.addAll(MarkStore.read(file!));
  }

  /// Wakes the long-polls (the app went away).
  void notifyDisconnected() => _changes.add(null);

  Trace get trace => Trace(header: header, events: events);

  SessionSummary get summary => SessionSummary(
    id: header.id,
    source: 'live',
    live: connected,
    app: header.app,
    environment: header.environment,
    device: header.device,
    platform: header.platform,
    startedAt: header.startedAt,
    endedAt: endedAt,
    eventCount: events.length,
    durationUs: events.isEmpty ? 0 : events.last.t,
    fileName: file == null ? null : p.basename(file!.path),
    path: file?.path,
  );
}

class const _CachedModel({
  required final SessionModel model,
  required final DateTime modified,
  required final int size,
});

class _ViewerClient {
  _ViewerClient(this.socket);

  final WebSocket socket;
  final Set<String> subscriptions = {};

  void send(String message) {
    try {
      socket.add(message);
    } catch (_) {
      // A closing socket; it will be removed on done.
    }
  }
}

/// The viewer build shipped with this package (`<package root>/ui`), or
/// null when it cannot be located (e.g. running from a snapshot without a
/// package config).
Future<Directory?> packagedUiDirectory() async {
  final Uri? uri;
  try {
    uri = await Isolate.resolvePackageUri(
      Uri.parse('package:chassis_devtools/chassis_devtools.dart'),
    );
  } on UnsupportedError {
    return null; // Native executable: uses its embedded UI.
  }
  if (uri == null) return null;
  final packageRoot = p.dirname(p.dirname(uri.toFilePath()));
  return Directory(p.join(packageRoot, 'ui'));
}

/// The default recordings directory: `~/.chassis/traces`.
Directory defaultTracesDirectory() {
  final home =
      Platform.environment['HOME'] ??
      Platform.environment['USERPROFILE'] ??
      Directory.systemTemp.path;
  return Directory(p.join(home, '.chassis', 'traces'));
}
