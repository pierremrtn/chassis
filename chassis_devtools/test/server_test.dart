import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_trace/chassis_trace.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final header = TraceHeader(
  id: 'live-1',
  startedAt: DateTime.utc(2026, 8, 23, 12),
  app: 'evolveme',
  environment: 'preprod',
  handlers: const [
    TraceHandler(
      message: 'LogMealCommand',
      handler: 'LogMealHandler',
      kind: 'command',
    ),
  ],
);

TraceEvent event(int seq) => TraceEvent(
  seq: seq,
  t: seq * 1000,
  kind: TraceEventKind.custom,
  data: {'name': 'e$seq', 'data': <String, Object?>{}},
);

/// A browser-side client of the viewer protocol.
class ViewerClient {
  ViewerClient(this.socket) {
    socket.listen((data) {
      final json = (jsonDecode(data as String) as Map).cast<String, Object?>();
      messages.add(json);
      _controller.add(json);
    });
  }

  final WebSocket socket;
  final List<Map<String, Object?>> messages = [];
  final StreamController<Map<String, Object?>> _controller =
      StreamController.broadcast();

  static Future<ViewerClient> connect(Uri base) async => ViewerClient(
    await WebSocket.connect('${base.replace(scheme: 'ws')}ws/viewer'),
  );

  Future<Map<String, Object?>> next(String type) => _controller.stream
      .firstWhere((m) => m['type'] == type)
      .timeout(const Duration(seconds: 5));

  void send(Map<String, Object?> message) => socket.add(jsonEncode(message));

  Future<void> close() => socket.close();
}

Future<Object?> getJson(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    if (response.statusCode != 200) {
      throw HttpException('${response.statusCode}: $body', uri: url);
    }
    return jsonDecode(body);
  } finally {
    client.close();
  }
}

Future<(int, Object?)> delete(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.deleteUrl(url);
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    return (response.statusCode, body.isEmpty ? null : jsonDecode(body));
  } finally {
    client.close();
  }
}

/// Polls [condition] for up to two seconds.
Future<void> waitFor(FutureOr<bool> Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 2));
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

Future<(int, String, String?)> get(Uri url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    return (response.statusCode, body, response.headers.contentType?.mimeType);
  } finally {
    client.close();
  }
}

/// Pauses one prune to exercise a reconnect during asynchronous deletion.
class PausingTraceStore({required super.directory, super.maxRecordings})
    extends TraceStore {
  Future<void> Function()? beforePrune;
  int completedPrunes = 0;

  @override
  Future<int> prune({DateTime? now, Set<String> exclude = const {}}) async {
    final pause = beforePrune;
    beforePrune = null;
    await pause?.call();
    final deleted = await super.prune(now: now, exclude: exclude);
    completedPrunes++;
    return deleted;
  }
}

void main() {
  late Directory tmp;
  late DevtoolsServer server;
  late Uri base;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('chassis_server');
    server = DevtoolsServer(
      store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
      uiDirectory: Directory(p.join(tmp.path, 'ui')),
      broadcastLatency: const Duration(milliseconds: 5),
    );
    await server.start(port: 0);
    base = server.url;
  });

  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  Future<WebSocket> connectApp() =>
      WebSocket.connect('${base.replace(scheme: 'ws')}ws/app');

  test('health and an empty session list', () async {
    final health = await getJson(base.resolve('/api/health')) as Map;
    expect(health['ok'], isTrue);
    expect(health['protocol'], viewerProtocolVersion);
    expect(await getJson(base.resolve('/api/sessions')), isEmpty);
  });

  test(
    'each app carries its map through reconnect, relay and recording',
    () async {
      final viewer = await ViewerClient.connect(base);
      addTearDown(viewer.close);
      await viewer.next('hello');
      TraceHeader mappedHeader(String id) => TraceHeader(
        id: id,
        startedAt: DateTime.now().toUtc(),
        app: id,
        staticMap: {
          'format': 'chassis-map',
          'version': 1,
          'package': id,
          'nodes': [
            {'id': 'vm:$id', 'kind': 'viewModel', 'name': id},
          ],
          'edges': [],
        },
      );
      final firstHeader = mappedHeader('one');
      final secondHeader = mappedHeader('two');
      final first = LiveSink(base.replace(scheme: 'ws', path: '/ws/app'));
      final second = LiveSink(base.replace(scheme: 'ws', path: '/ws/app'));
      first.start(firstHeader);
      second.start(secondHeader);
      first.add(event(1));
      second.add(event(1));
      await waitFor(
        () =>
            server.liveSessions.length == 2 &&
            server.liveSessions.every((s) => s.eventCount == 1),
      );
      expect(server.mapFile, isNull);

      for (final h in [firstHeader, secondHeader]) {
        final ready = viewer.next('session');
        viewer.send({'type': 'subscribe', 'sessionId': h.id});
        final message = await ready;
        expect((message['header'] as Map)['staticMap'], h.staticMap);
        final trace = TraceCodec.decode(
          (await get(base.resolve('/api/sessions/${h.id}'))).$2,
        );
        expect(buildGraph(SessionModel.build(trace), null).nodes.keys, [
          'vm:${h.id}',
        ]);
      }

      await first.close();
      await second.close();
      await waitFor(() => server.liveSessions.every((s) => !s.live));
      await server.stop();

      // A fresh server needs neither the app directory nor --map to reopen
      // these recordings. The apps can also resume their original sessions.
      server = DevtoolsServer(
        store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
      );
      await server.start(port: 0);
      base = server.url;
      for (final h in [firstHeader, secondHeader]) {
        final file = server.store.fileFor(h);
        final trace = TraceCodec.decode(file.readAsStringSync());
        expect(trace.header.staticMap, h.staticMap);
        expect(buildGraph(SessionModel.build(trace), null).nodes.keys, [
          'vm:${h.id}',
        ]);
      }
      final resumed = LiveSink(base.replace(scheme: 'ws', path: '/ws/app'));
      addTearDown(resumed.close);
      resumed.start(firstHeader);
      resumed.add(event(2));
      await waitFor(
        () =>
            server.liveSessions.any((s) => s.id == 'one' && s.eventCount == 2),
      );
      final trace = TraceCodec.decode(
        (await get(base.resolve('/api/sessions/one'))).$2,
      );
      expect(trace.header.staticMap, firstHeader.staticMap);
      expect(trace.events.map((e) => e.seq), [1, 2]);
    },
  );

  test('serves a placeholder page when the UI is not built', () async {
    final (status, body, mime) = await get(base);
    expect(status, 200);
    expect(mime, 'text/html');
    expect(body, contains('npm run build'));
  });

  test('serves embedded distribution assets without package sources', () async {
    final bundled = DevtoolsServer(
      store: TraceStore(directory: null),
      bundledUi: {
        '/index.html': base64Encode(
          gzip.encode(utf8.encode('<h1>embedded</h1>')),
        ),
        '/assets/app-123.js': base64Encode(
          gzip.encode(utf8.encode('const ready = true;')),
        ),
      },
    );
    await bundled.start(port: 0);
    addTearDown(bundled.stop);
    final (status, body, mime) = await get(bundled.url);
    expect(status, 200);
    expect(body, '<h1>embedded</h1>');
    expect(mime, 'text/html');
    expect((await get(bundled.url.resolve('/session/example'))).$2, body);
    final asset = await get(bundled.url.resolve('/assets/app-123.js'));
    expect(asset.$2, 'const ready = true;');
    expect(asset.$3, 'text/javascript');
    expect((await get(bundled.url.resolve('/assets/missing.js'))).$1, 404);
  });

  test('serves the UI build with SPA fallback and cache headers', () async {
    final ui = Directory(p.join(tmp.path, 'ui'))..createSync();
    File(p.join(ui.path, 'index.html')).writeAsStringSync('<h1>viewer</h1>');
    Directory(p.join(ui.path, 'assets')).createSync();
    File(p.join(ui.path, 'assets', 'app-abc.js')).writeAsStringSync('1');
    expect((await get(base)).$2, '<h1>viewer</h1>');
    expect((await get(base.resolve('/session/42'))).$2, '<h1>viewer</h1>');
    final (status, body, mime) = await get(base.resolve('/assets/app-abc.js'));
    expect(status, 200);
    expect(body, '1');
    expect(mime, 'text/javascript');
  });

  test(
    'an app session is held, listed, served, persisted, and relayed',
    () async {
      final viewer = await ViewerClient.connect(base);
      await viewer.next('hello');

      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      await viewer.next('session-started');

      // Listed as live.
      var sessions = await getJson(base.resolve('/api/sessions')) as List;
      expect(sessions, hasLength(1));
      expect((sessions.single as Map)['id'], 'live-1');
      expect((sessions.single as Map)['live'], isTrue);
      expect((sessions.single as Map)['source'], 'live');

      // Subscribe before events: the viewer gets the session then batches.
      viewer.send({'type': 'subscribe', 'sessionId': 'live-1', 'afterSeq': 0});
      final session = await viewer.next('session');
      expect(session['live'], isTrue);
      expect((session['header'] as Map)['app'], 'evolveme');

      app.add(TraceCodec.encodeEventLine(event(1)));
      app.add(TraceCodec.encodeEventLine(event(2)));
      final batch = await viewer.next('events');
      final seqs = [for (final e in batch['events'] as List) (e as Map)['seq']];
      expect(seqs, isNotEmpty);
      // Both events arrive (possibly in one or two batches).
      if (seqs.length == 1) {
        final second = await viewer.next('events');
        seqs.addAll([
          for (final e in second['events'] as List) (e as Map)['seq'],
        ]);
      }
      expect(seqs, [1, 2]);

      // Snapshot over REST.
      final doc = await getJson(base.resolve('/api/sessions/live-1')) as Map;
      expect(doc['format'], 'chassis-trace');
      expect((doc['events'] as List), hasLength(2));

      // The app goes away: ended, still listed (in memory), persisted to disk.
      await app.close();
      final ended = await viewer.next('session-ended');
      expect(ended['sessionId'], 'live-1');
      sessions = await getJson(base.resolve('/api/sessions')) as List;
      expect(
        sessions,
        hasLength(1),
        reason: 'its own file is not listed twice',
      );
      expect((sessions.single as Map)['live'], isFalse);
      expect((sessions.single as Map)['endedAt'], isNotNull);

      await Future<void>.delayed(const Duration(milliseconds: 150));
      final files = Directory(p.join(tmp.path, 'traces')).listSync();
      expect(files, hasLength(1));
      final persisted = TraceCodec.decode(
        (files.single as File).readAsStringSync(),
      );
      expect(persisted.header.id, 'live-1');
      expect(persisted.events.map((e) => e.seq), [1, 2]);
      expect(p.basename(files.single.path), endsWith('.chassis-trace.ndjson'));
      expect(p.basename(files.single.path), contains('evolveme'));

      await viewer.close();
    },
  );

  test('a reconnecting app resumes its session without duplicates', () async {
    final app1 = await connectApp();
    app1.add(TraceCodec.encodeHeaderLine(header));
    app1.add(TraceCodec.encodeEventLine(event(1)));
    app1.add(TraceCodec.encodeEventLine(event(2)));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await app1.close();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final app2 = await connectApp();
    app2.add(TraceCodec.encodeHeaderLine(header));
    app2.add(TraceCodec.encodeEventLine(event(2))); // re-sent: ignored
    app2.add(TraceCodec.encodeEventLine(event(3)));
    await Future<void>.delayed(const Duration(milliseconds: 50));

    final doc = await getJson(base.resolve('/api/sessions/live-1')) as Map;
    expect(
      [for (final e in doc['events'] as List) (e as Map)['seq']],
      [1, 2, 3],
    );
    expect(server.liveSessions.single.live, isTrue);
    await app2.close();
  });

  test(
    'an app reconnecting after a server restart resumes its recording',
    () async {
      // Session recorded by a first server process.
      final app1 = await connectApp();
      app1.add(TraceCodec.encodeHeaderLine(header));
      app1.add(TraceCodec.encodeEventLine(event(1)));
      app1.add(TraceCodec.encodeEventLine(event(2)));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await app1.close();
      await server.stop();
      final recording = Directory(p.join(tmp.path, 'traces'))
          .listSync()
          .whereType<File>()
          .single;

      // A new server process on the same recordings directory.
      server = DevtoolsServer(
        store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
        uiDirectory: Directory(p.join(tmp.path, 'ui')),
        broadcastLatency: const Duration(milliseconds: 5),
      );
      await server.start(port: 0);
      base = server.url;

      // The app is still up: it reconnects and re-sends its header.
      final app2 = await connectApp();
      app2.add(TraceCodec.encodeHeaderLine(header));
      app2.add(TraceCodec.encodeEventLine(event(2))); // re-sent: ignored
      app2.add(TraceCodec.encodeEventLine(event(3)));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await app2.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // History and new events in one session, one header on disk.
      final doc = await getJson(base.resolve('/api/sessions/live-1')) as Map;
      expect(
        [for (final e in doc['events'] as List) (e as Map)['seq']],
        [1, 2, 3],
      );
      final lines = recording
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .toList();
      expect(lines.where((l) => l.contains('"format"')), hasLength(1));
      expect(TraceCodec.decode(lines.join('\n')).events, hasLength(3));
      // Listed once, as the live session (its file is not listed twice).
      final sessions = await getJson(base.resolve('/api/sessions')) as List;
      expect(sessions, hasLength(1));
      expect((sessions.single as Map)['id'], 'live-1');
    },
  );

  test(
    'a viewer subscribing late receives the backlog after afterSeq',
    () async {
      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      for (var i = 1; i <= 5; i++) {
        app.add(TraceCodec.encodeEventLine(event(i)));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final viewer = await ViewerClient.connect(base);
      await viewer.next('hello');
      viewer.send({'type': 'subscribe', 'sessionId': 'live-1', 'afterSeq': 3});
      final batch = await viewer.next('events');
      expect(
        [for (final e in batch['events'] as List) (e as Map)['seq']],
        [4, 5],
      );

      viewer.send({'type': 'subscribe', 'sessionId': 'nope'});
      final error = await viewer.next('error');
      expect(error['sessionId'], 'nope');
      await viewer.close();
      await app.close();
    },
  );

  test('an unsupported trace version closes the app socket', () async {
    final app = await connectApp();
    final closed = Completer<void>();
    app.listen((_) {}, onDone: closed.complete);
    app.add('{"format":"chassis-trace","version":99,"session":{}}');
    await closed.future.timeout(const Duration(seconds: 5));
    expect(app.closeCode, WebSocketStatus.unsupportedData);
  });

  test('trace files are listed, served raw, and resolved by id', () async {
    final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
    final file = File(p.join(dir.path, 'old.chassis-trace.json'));
    final trace = Trace(
      header: TraceHeader(
        id: 'file-session',
        startedAt: DateTime.utc(2026, 8, 20),
        app: 'evolveme',
        device: 'iPhone SE',
      ),
      events: [event(1), event(2), event(3)],
    );
    file.writeAsStringSync(TraceCodec.encodeJson(trace));
    File(p.join(dir.path, 'notes.txt')).writeAsStringSync('ignored');

    final sessions = await getJson(base.resolve('/api/sessions')) as List;
    expect(sessions, hasLength(1));
    final summary = sessions.single as Map;
    expect(summary['id'], 'file:old.chassis-trace.json');
    expect(summary['source'], 'file');
    expect(summary['eventCount'], 3);
    expect(summary['durationUs'], 3000);
    expect(summary['device'], 'iPhone SE');

    final (status, body, mime) = await get(
      base.resolve('/api/sessions/file:old.chassis-trace.json'),
    );
    expect(status, 200);
    expect(mime, 'application/json');
    expect(TraceCodec.decode(body).events, hasLength(3));

    expect((await get(base.resolve('/api/sessions/file:missing'))).$1, 404);
  });

  test('a recording with a repeated header still lists and opens', () async {
    // Written by a viewer restarted mid-session before resume existed.
    final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
    File(p.join(dir.path, 'twice.chassis-trace.ndjson')).writeAsStringSync(
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '${TraceCodec.encodeEventLine(event(1))}\n'
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '${TraceCodec.encodeEventLine(event(2))}\n',
    );
    final sessions = await getJson(base.resolve('/api/sessions')) as List;
    expect((sessions.single as Map)['eventCount'], 2);
  });

  test('an unreadable file is skipped, the listing survives', () async {
    final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
    File(p.join(dir.path, 'bad.chassis-trace.ndjson')).writeAsStringSync(
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '{"t":1,"kind":"custom"}\n', // an event without seq
    );
    File(p.join(dir.path, 'good.chassis-trace.ndjson')).writeAsStringSync(
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '${TraceCodec.encodeEventLine(event(1))}\n',
    );
    final sessions = await getJson(base.resolve('/api/sessions')) as List;
    expect(
      [for (final s in sessions) (s as Map)['fileName']],
      ['good.chassis-trace.ndjson'],
    );
  });

  test('explicit files given on the command line are listed too', () async {
    final extra = File(p.join(tmp.path, 'given.chassis-trace.ndjson'));
    extra.writeAsStringSync(
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '${TraceCodec.encodeEventLine(event(1))}\n',
    );
    final store = TraceStore(directory: null, files: [extra]);
    final list = await store.list();
    expect(list.single.fileName, 'given.chassis-trace.ndjson');
    expect(list.single.eventCount, 1);
    expect(await store.fileById(list.single.id), isNotNull);
  });

  test('prune removes recordings older than the retention', () async {
    final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
    final old = File(p.join(dir.path, 'old.chassis-trace.ndjson'))
      ..writeAsStringSync(TraceCodec.encodeHeaderLine(header));
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 40)));
    // With an event: a recording without one is dropped whatever its age.
    File(p.join(dir.path, 'new.chassis-trace.ndjson')).writeAsStringSync(
      '${TraceCodec.encodeHeaderLine(header)}\n'
      '${TraceCodec.encodeEventLine(event(1))}\n',
    );
    final deleted = await server.store.prune();
    expect(deleted, 1);
    expect(old.existsSync(), isFalse);
  });

  test('prune keeps the newest recordings within the bounds', () async {
    final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
    final files = <File>[];
    for (var i = 0; i < 5; i++) {
      final file = File(p.join(dir.path, 'r$i.chassis-trace.ndjson'))
        ..writeAsStringSync(
          '${TraceCodec.encodeHeaderLine(header)}\n'
          '${TraceCodec.encodeEventLine(event(1))}\n',
        );
      file.setLastModifiedSync(
        DateTime.now().subtract(Duration(minutes: 5 - i)),
      );
      files.add(file);
    }
    final marks = File(p.join(dir.path, 'r0.marks.json'))
      ..writeAsStringSync('[]');
    final empty = File(p.join(dir.path, 'empty.chassis-trace.ndjson'))
      ..writeAsStringSync('${TraceCodec.encodeHeaderLine(header)}\n')
      ..setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));

    // The newest three, whatever their age; the sidecar goes with its
    // trace; a recording without events goes too, unless it is being written.
    final byCount = TraceStore(directory: dir, maxRecordings: 3);
    expect(await byCount.prune(exclude: {empty.path}), 2);
    expect(
      [for (final f in files) f.existsSync()],
      [false, false, true, true, true],
    );
    expect(marks.existsSync(), isFalse);
    expect(empty.existsSync(), isTrue);
    expect(await byCount.prune(), 1);
    expect(empty.existsSync(), isFalse);

    // Under the size cap: room for two, oldest first out.
    final size = files[4].lengthSync();
    final bySize = TraceStore(
      directory: dir,
      maxRecordings: 0,
      maxBytes: size * 2 + 1,
    );
    expect(await bySize.prune(), 1);
    expect(
      [for (final f in files) f.existsSync()],
      [false, false, false, true, true],
    );
  });

  for (final bySize in [false, true]) {
    test(
      'retention by ${bySize ? 'size' : 'count'} prunes ended sessions while preserving active writes',
      () async {
        await server.stop();
        final directory = Directory(p.join(tmp.path, 'traces'));
        server = DevtoolsServer(
          store: TraceStore(
            directory: directory,
            maxRecordings: bySize ? 0 : 1,
            maxBytes: bySize ? 1 : 0,
          ),
        );
        await server.start(port: 0);
        base = server.url;
        final activeHeader = TraceHeader(
          id: 'active',
          startedAt: DateTime.now().toUtc(),
        );
        final active = await connectApp();
        active.add(TraceCodec.encodeHeaderLine(activeHeader));
        active.add(TraceCodec.encodeEventLine(event(1)));
        final activeFile = server.store.fileFor(activeHeader);
        await waitFor(() => activeFile.existsSync());

        File? previous;
        for (var i = 0; i < 3; i++) {
          final endedHeader = TraceHeader(
            id: 'ended-$i',
            startedAt: DateTime.now().toUtc(),
          );
          final app = await connectApp();
          app.add(TraceCodec.encodeHeaderLine(endedHeader));
          app.add(TraceCodec.encodeEventLine(event(1)));
          await waitFor(
            () => server.liveSessions.any(
              (s) => s.id == endedHeader.id && s.eventCount == 1,
            ),
          );
          await app.close();
          final file = server.store.fileFor(endedHeader);
          await waitFor(
            () =>
                file.existsSync() &&
                (previous == null || !previous.existsSync()),
          );
          await waitFor(
            () => server.liveSessions.where((s) => !s.live).length == 1,
          );
          expect(activeFile.existsSync(), isTrue);
          final sessions = await getJson(base.resolve('/api/sessions')) as List;
          expect(
            sessions,
            hasLength(2),
            reason: 'no stale or duplicate listing',
          );
          expect(
            TraceCodec.decode(file.readAsStringSync()).events,
            hasLength(1),
          );
          previous = file;
        }

        active.add(TraceCodec.encodeEventLine(event(2)));
        await active.close();
        await waitFor(() => !previous!.existsSync());
        await waitFor(
          () =>
              server.liveSessions.length == 1 &&
              !server.liveSessions.single.live,
        );
        expect(
          TraceCodec.decode(activeFile.readAsStringSync()).events,
          hasLength(2),
        );
        expect(await getJson(base.resolve('/api/sessions')), hasLength(1));
      },
    );
  }

  test(
    'a reconnect waits for retention before reopening a pruned recording',
    () async {
      await server.stop();
      final directory = Directory(p.join(tmp.path, 'traces'));
      final store = PausingTraceStore(directory: directory, maxRecordings: 1);
      server = DevtoolsServer(store: store);
      await server.start(port: 0);
      base = server.url;
      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      app.add(TraceCodec.encodeEventLine(event(1)));
      final file = store.fileFor(header);
      await waitFor(() => file.existsSync() && store.completedPrunes >= 2);
      // The next prune will discard this session in favor of a newer file.
      final newer = File(p.join(directory.path, 'newer.chassis-trace.json'));
      newer.writeAsStringSync(
        TraceCodec.encodeJson(Trace(header: header, events: [event(1)])),
      );
      newer.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 1)));

      final entered = Completer<void>();
      final release = Completer<void>();
      store.beforePrune = () async {
        entered.complete();
        await release.future;
      };
      await app.close();
      await entered.future.timeout(const Duration(seconds: 2));
      final reconnect = await connectApp();
      try {
        reconnect.add(TraceCodec.encodeHeaderLine(header));
        reconnect.add(TraceCodec.encodeEventLine(event(2)));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(server.liveSessions.single.live, isFalse);
        release.complete();
        await waitFor(() {
          if (!file.existsSync()) return false;
          try {
            return TraceCodec.decode(file.readAsStringSync()).events.last.seq ==
                2;
          } on FormatException {
            return false;
          }
        });
        final trace = TraceCodec.decode(file.readAsStringSync());
        expect(trace.header.id, header.id);
        expect(trace.events.map((e) => e.seq), [2]);
        expect(
          file.readAsLinesSync().where((line) => line.contains('"format"')),
          hasLength(1),
        );
        expect(server.liveSessions.single.live, isTrue);
      } finally {
        if (!release.isCompleted) release.complete();
        await reconnect.close();
      }
    },
  );

  test(
    'a session that ends without an event is dropped, file included',
    () async {
      final viewer = await ViewerClient.connect(base);
      await viewer.next('hello');
      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      await viewer.next('session-started');
      final file = server.store.fileFor(header);
      // The header reaches the disk before the app leaves.
      await waitFor(() => file.existsSync());
      await app.close();
      await viewer.next('session-ended');
      await waitFor(() => !file.existsSync());
      expect(await getJson(base.resolve('/api/sessions')), isEmpty);
      await viewer.close();
    },
  );

  test(
    'DELETE removes a recording and its marks, never a live session',
    () async {
      final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
      final file = File(p.join(dir.path, 'old.chassis-trace.json'))
        ..writeAsStringSync(
          TraceCodec.encodeJson(Trace(header: header, events: [event(1)])),
        );
      final marks = File(p.join(dir.path, 'old.marks.json'))
        ..writeAsStringSync('[]');
      final url = base.resolve('/api/sessions/file:old.chassis-trace.json');
      final r1 = await delete(url);
      expect(r1.$1, 200);
      expect(r1.$2, {'deleted': 1});
      expect(file.existsSync(), isFalse);
      expect(marks.existsSync(), isFalse);
      expect((await delete(url)).$1, 404);

      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      app.add(TraceCodec.encodeEventLine(event(1)));
      await waitFor(() async {
        final sessions = await getJson(base.resolve('/api/sessions')) as List;
        return sessions.isNotEmpty &&
            (sessions.single as Map)['eventCount'] == 1;
      });
      expect((await delete(base.resolve('/api/sessions/live-1'))).$1, 409);

      // Ended: deletable, from memory and from disk.
      await app.close();
      await waitFor(() async {
        final sessions = await getJson(base.resolve('/api/sessions')) as List;
        return (sessions.single as Map)['live'] == false;
      });
      final recording = server.store.fileFor(header);
      final r2 = await delete(base.resolve('/api/sessions/live-1'));
      expect(r2.$1, 200);
      expect(r2.$2, {'deleted': 1});
      expect(await getJson(base.resolve('/api/sessions')), isEmpty);
      expect(recording.existsSync(), isFalse);
    },
  );

  test(
    'DELETE /api/sessions clears the recordings, not the live session',
    () async {
      final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
      for (final name in ['a', 'b']) {
        File(p.join(dir.path, '$name.chassis-trace.json')).writeAsStringSync(
          TraceCodec.encodeJson(Trace(header: header, events: [event(1)])),
        );
      }
      final app = await connectApp();
      app.add(TraceCodec.encodeHeaderLine(header));
      app.add(TraceCodec.encodeEventLine(event(1)));
      await waitFor(() async {
        final sessions = await getJson(base.resolve('/api/sessions')) as List;
        return sessions.length == 3;
      });
      // The live recording is on disk (the writer flushed) and is spared.
      await waitFor(() => server.store.fileFor(header).existsSync());
      final r = await delete(base.resolve('/api/sessions'));
      expect(r.$1, 200);
      expect(r.$2, {'deleted': 2});
      final sessions = await getJson(base.resolve('/api/sessions')) as List;
      expect(sessions, hasLength(1));
      expect((sessions.single as Map)['live'], isTrue);
      expect(dir.listSync().whereType<File>().map((f) => p.basename(f.path)), [
        p.basename(server.store.fileFor(header).path),
      ]);
      await app.close();
    },
  );

  test('/api/map serves the configured map or 404', () async {
    expect((await get(base.resolve('/api/map'))).$1, 404);
    final mapFile = File(p.join(tmp.path, 'map.json'))
      ..writeAsStringSync('{"nodes":[]}');
    final withMap = DevtoolsServer(
      store: TraceStore(directory: null),
      mapFile: mapFile,
    );
    await withMap.start(port: 0);
    try {
      final (status, body, _) = await get(withMap.url.resolve('/api/map'));
      expect(status, 200);
      expect(body, '{"nodes":[]}');
    } finally {
      await withMap.stop();
    }
  });
}
