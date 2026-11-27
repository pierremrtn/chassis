// The session query routes — overview, events (+ follow), dispatches,
// state, errors, marks — on a server fed with the sample trace through the
// app socket (as `replay` does) and through a recording on disk, as JSON
// and as text.
import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_trace/chassis_trace.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final File fixture = File(
  '../chassis_trace/test/fixtures/sample.chassis-trace.json',
);

Future<(int, String, String?)> get(Uri url, {String? accept}) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(url);
    if (accept != null) request.headers.set('accept', accept);
    final response = await request.close();
    final body = await utf8.decodeStream(response);
    return (response.statusCode, body, response.headers.contentType?.mimeType);
  } finally {
    client.close();
  }
}

Future<(int, String)> post(Uri url, Object? body, {String? accept}) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    request.headers.contentType = ContentType.json;
    if (accept != null) request.headers.set('accept', accept);
    request.write(jsonEncode(body));
    final response = await request.close();
    return (response.statusCode, await utf8.decodeStream(response));
  } finally {
    client.close();
  }
}

Future<Object?> getJson(Uri url) async {
  final (status, body, _) = await get(url);
  if (status != 200) throw HttpException('$status: $body', uri: url);
  return jsonDecode(body);
}

void main() {
  late Directory tmp;
  late DevtoolsServer server;
  late Uri base;
  late Trace trace;

  setUpAll(() {
    trace = TraceCodec.decode(fixture.readAsStringSync());
  });

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('chassis_api');
    server = DevtoolsServer(
      store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
      broadcastLatency: const Duration(milliseconds: 5),
    );
    await server.start(port: 0);
    base = server.url;
  });

  tearDown(() async {
    await server.stop();
    tmp.deleteSync(recursive: true);
  });

  /// Streams the fixture through the app socket, all at once.
  Future<WebSocket> feedFixture({int? upTo}) async {
    final app = await WebSocket.connect('${base.replace(scheme: 'ws')}ws/app');
    app.add(TraceCodec.encodeHeaderLine(trace.header));
    for (final event in trace.events) {
      if (upTo != null && event.seq > upTo) break;
      app.add(TraceCodec.encodeEventLine(event));
    }
    await Future<void>.delayed(const Duration(milliseconds: 80));
    return app;
  }

  Uri api(String path, [Map<String, String>? query]) => base
      .resolve('/api/sessions/sample/$path')
      .replace(queryParameters: query);

  group('live session', () {
    test('overview, as JSON and as text', () async {
      final app = await feedFixture();
      final json = await getJson(api('overview')) as Map;
      expect(json['eventCount'], 90);
      expect(json['errorCount'], 4);
      expect(json['uncaughtErrorCount'], 2);
      expect((json['viewModels'] as List), hasLength(3));
      final (status, text, mime) = await get(
        api('overview'),
        accept: 'text/plain',
      );
      expect(status, 200);
      expect(mime, 'text/plain');
      expect(text, startsWith('session sample · evolveme · preprod'));
      expect(text, contains('ViewModels (3, 0 alive)'));
      // ?format=text works without the header (curl-friendly).
      expect((await get(api('overview', {'format': 'text'}))).$3, 'text/plain');
      await app.close();
    });

    test('events: filters, cursor, limit', () async {
      final app = await feedFixture();
      final all = await getJson(api('events')) as Map;
      expect((all['events'] as List), hasLength(90));
      expect(all['hasMore'], isFalse);
      expect(all['nextAfterSeq'], 90);
      expect(all['live'], isTrue);
      expect(all['sessionId'], 'sample');

      final page =
          await getJson(api('events', {'afterSeq': '10', 'limit': '3'})) as Map;
      expect(
        [for (final e in page['events'] as List) (e as Map)['seq']],
        [11, 12, 13],
      );
      expect(page['hasMore'], isTrue);
      expect(page['nextAfterSeq'], 13);

      final kinds = await getJson(
        api('events', {'kind': 'resultReceived,watchEnded'}),
      ) as Map;
      expect((kinds['events'] as List), hasLength(12));

      final vm = await getJson(
        api('events', {'vm': 'FoodSearchViewModel#3', 'kind': 'dispatchSent'}),
      ) as Map;
      expect(
        [for (final e in vm['events'] as List) (e as Map)['seq']],
        [36, 42, 47],
      );

      final flow = await getJson(api('events', {'dispatchId': '3'})) as Map;
      expect(
        [for (final e in flow['events'] as List) (e as Map)['seq']],
        [12, 13, 14, 17],
      );

      final window =
          await getJson(api('events', {'from': '7613', 'to': '7803'})) as Map;
      expect((window['events'] as List), hasLength(5));

      final (status, text, _) = await get(
        api('events', {'limit': '2'}),
        accept: 'text/plain',
      );
      expect(status, 200);
      final lines = text.trimRight().split('\n');
      expect(lines, hasLength(3));
      expect(lines[0], startsWith('#1      +00:00.000   custom'));
      expect(lines[2], '… more events after seq 2');
      await app.close();
    });

    test('events: malformed queries are 400', () async {
      final app = await feedFixture(upTo: 5);
      expect((await get(api('events', {'kind': 'nope'}))).$1, 400);
      expect((await get(api('events', {'afterSeq': 'x'}))).$1, 400);
      expect((await get(api('events', {'vm': 'A#b'}))).$1, 400);
      expect((await get(api('events', {'limit': '0'}))).$1, 400);
      final (status, body, mime) = await get(
        api('events', {'kind': 'nope'}),
        accept: 'text/plain',
      );
      expect(status, 400);
      expect(mime, 'text/plain');
      expect(body, startsWith('error: unknown kind "nope"'));
      await app.close();
    });

    test('dispatches/:id', () async {
      final app = await feedFixture();
      final json = await getJson(api('dispatches/3')) as Map;
      expect((json['flow'] as Map)['messageType'], 'LogMealCommand');
      expect((json['steps'] as List), hasLength(4));
      expect((json['effects'] as List), hasLength(2));
      final (status, text, _) = await get(
        api('dispatches/4'),
        accept: 'text/plain',
      );
      expect(status, 200);
      expect(text, startsWith('flow #4 · command · LogMealCommand'));
      expect((await get(api('dispatches/99'))).$1, 404);
      expect((await get(api('dispatches/x'))).$1, 400);
      await app.close();
    });

    test('state', () async {
      final app = await feedFixture();
      final latest =
          await getJson(api('state', {'vm': 'JournalViewModel'})) as Map;
      expect((latest['state'] as Map)['seq'], 81);
      expect(latest.containsKey('diff'), isFalse);
      final at = await getJson(
        api('state', {'vm': 'JournalViewModel', 'seq': '18', 'diff': '1'}),
      ) as Map;
      expect((at['state'] as Map)['seq'], 18);
      expect((at['previous'] as Map)['seq'], 9);
      expect((at['diff'] as Map)['changes'], {'lastLoggedId': 'changed'});
      final byT = await getJson(
        api('state', {'vm': 'WeightViewModel#2', 't': '286100'}),
      ) as Map;
      expect((byT['state'] as Map)['seq'], 57);
      final (status, text, _) = await get(
        api('state', {'vm': 'JournalViewModel', 'seq': '18', 'diff': '1'}),
        accept: 'text/plain',
      );
      expect(status, 200);
      expect(text, contains("~ lastLoggedId: null → '8f21-b0'"));
      expect((await get(api('state'))).$1, 400);
      expect((await get(api('state', {'vm': 'Nope'}))).$1, 404);
      expect(
        (await get(api('state', {'vm': 'Nope'}))).$2,
        contains('known: JournalViewModel#1'),
      );
      expect(
        (await get(api('state', {'vm': 'JournalViewModel', 'seq': 'x'}))).$1,
        400,
      );
      await app.close();
    });

    test('errors', () async {
      final app = await feedFixture();
      final json = await getJson(api('errors')) as Map;
      expect(
        [for (final e in json['errors'] as List) (e as Map)['seq']],
        [70, 82, 89, 90],
      );
      expect(json['nextAfterSeq'], 90);
      expect((json['errors'] as List)[2], containsPair('source', 'framework'));
      final after = await getJson(api('errors', {'afterSeq': '70'})) as Map;
      expect((after['errors'] as List), hasLength(3));
      final (status, text, _) = await get(
        api('errors', {'afterSeq': '82'}),
        accept: 'text/plain',
      );
      expect(status, 200);
      expect(text, startsWith('#89     +00:00.417   uncaughtError'));
      expect(text, contains('\n  framework · fatal · widgets library'));
      final (_, none, _) = await get(
        api('errors', {'afterSeq': '90'}),
        accept: 'text/plain',
      );
      expect(none.trim(), '(no errors)');
      await app.close();
    });

    test('unknown session and unknown route', () async {
      expect((await get(base.resolve('/api/sessions/nope/overview'))).$1, 404);
      final app = await feedFixture(upTo: 3);
      expect((await get(api('nope'))).$1, 404);
      await app.close();
    });
  });

  group('follow', () {
    test(
      'returns once the session is idle after events past the cursor',
      () async {
        final app = await feedFixture(upTo: 5);
        final sw = Stopwatch()..start();
        final json = await getJson(
          api('events', {
            'afterSeq': '3',
            'follow': '1',
            'idle': '150',
            'timeout': '5000',
          }),
        ) as Map;
        sw.stop();
        expect(
          [for (final e in json['events'] as List) (e as Map)['seq']],
          [4, 5],
        );
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(140));
        expect(sw.elapsedMilliseconds, lessThan(2000));
        await app.close();
      },
    );

    test('waits for the first event, then for the burst to settle', () async {
      final app = await feedFixture(upTo: 5);
      final sw = Stopwatch()..start();
      final pending = getJson(
        api('events', {
          'afterSeq': '5',
          'follow': '1',
          'idle': '150',
          'timeout': '5000',
        }),
      );
      // A burst: three events 40 ms apart, then silence.
      for (final seq in [6, 7, 8]) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        app.add(TraceCodec.encodeEventLine(trace.events[seq - 1]));
      }
      final json = await pending as Map;
      sw.stop();
      expect(
        [for (final e in json['events'] as List) (e as Map)['seq']],
        [6, 7, 8],
      );
      // ~120 ms of burst + 150 ms idle.
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(250));
      expect(sw.elapsedMilliseconds, lessThan(2000));
      await app.close();
    });

    test('returns empty at the timeout', () async {
      final app = await feedFixture(upTo: 5);
      final sw = Stopwatch()..start();
      final json = await getJson(
        api('events', {
          'afterSeq': '5',
          'follow': '1',
          'idle': '50',
          'timeout': '200',
        }),
      ) as Map;
      sw.stop();
      expect(json['events'], isEmpty);
      expect(json['nextAfterSeq'], 5);
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(190));
      expect(sw.elapsedMilliseconds, lessThan(1500));
      await app.close();
    });

    test('returns when the app disconnects', () async {
      final app = await feedFixture(upTo: 5);
      final pending = getJson(
        api('events', {
          'afterSeq': '5',
          'follow': '1',
          'idle': '1000',
          'timeout': '10000',
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await app.close();
      final json = await pending.timeout(const Duration(seconds: 3)) as Map;
      expect(json['events'], isEmpty);
      expect(json['live'], isFalse);
    });

    test('a recording answers immediately', () async {
      final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
      File(p.join(dir.path, 'sample.chassis-trace.json'))
          .writeAsStringSync(fixture.readAsStringSync());
      final sw = Stopwatch()..start();
      final json = await getJson(
        base
            .resolve('/api/sessions/file:sample.chassis-trace.json/events')
            .replace(
              queryParameters: {
                'afterSeq': '86',
                'follow': '1',
                'idle': '2000',
                'timeout': '5000',
              },
            ),
      ) as Map;
      expect(
        [for (final e in json['events'] as List) (e as Map)['seq']],
        [87, 88, 89, 90],
      );
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });
  });

  group('marks', () {
    test(
      'placed on a live session, listed, persisted to the sidecar',
      () async {
        final app = await feedFixture(upTo: 20);
        final (status, body) = await post(api('marks'), {'label': 'start'});
        expect(status, 200);
        final mark = jsonDecode(body) as Map;
        expect(mark['seq'], 20);
        expect(mark['label'], 'start');
        expect(mark['t'], greaterThanOrEqualTo(trace.events[19].t));
        expect(DateTime.parse(mark['at'] as String).isUtc, isTrue);

        final (textStatus, textBody) = await post(api('marks'), {
          'label': 'end',
        }, accept: 'text/plain');
        expect(textStatus, 200);
        expect(textBody, startsWith('mark #20 +'));
        expect(textBody.trim(), endsWith(' end'));

        final list = await getJson(api('marks')) as List;
        expect(list.map((m) => (m as Map)['label']), ['start', 'end']);
        final (_, text, _) = await get(api('marks'), accept: 'text/plain');
        expect(text.trimRight().split('\n'), hasLength(2));

        await Future<void>.delayed(const Duration(milliseconds: 150));
        final recording = Directory(p.join(tmp.path, 'traces'))
            .listSync()
            .whereType<File>()
            .firstWhere((f) => f.path.endsWith('.chassis-trace.ndjson'));
        final sidecar = MarkStore.sidecarFor(recording);
        expect(sidecar.existsSync(), isTrue);
        expect(p.basename(sidecar.path), endsWith('.marks.json'));
        expect(p.basename(sidecar.path), isNot(contains('chassis-trace')));
        expect(MarkStore.read(recording).map((m) => m.label), ['start', 'end']);
        // The sidecar is not listed as a session.
        final sessions = await getJson(base.resolve('/api/sessions')) as List;
        expect(sessions, hasLength(1));
        await app.close();
      },
    );

    test(
      'a recording keeps its marks across a restart, and accepts new ones',
      () async {
        final app = await feedFixture(upTo: 20);
        await post(api('marks'), {'label': 'start'});
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await app.close();
        await server.stop();

        server = DevtoolsServer(
          store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
          broadcastLatency: const Duration(milliseconds: 5),
        );
        await server.start(port: 0);
        base = server.url;
        final sessions = await getJson(base.resolve('/api/sessions')) as List;
        final id = (sessions.single as Map)['id'] as String;
        expect(id, startsWith('file:'));
        final marks = base.resolve('/api/sessions/$id/marks');
        expect(
          ((await getJson(marks)) as List).map((m) => (m as Map)['label']),
          ['start'],
        );
        final (status, body) = await post(marks, {'label': 'later'});
        expect(status, 200);
        expect((jsonDecode(body) as Map)['seq'], 20);
        expect(((await getJson(marks)) as List), hasLength(2));
      },
    );

    test('a resumed live session reloads its marks', () async {
      final app1 = await feedFixture(upTo: 10);
      await post(api('marks'), {'label': 'first'});
      await Future<void>.delayed(const Duration(milliseconds: 150));
      await app1.close();
      await server.stop();
      server = DevtoolsServer(
        store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
        broadcastLatency: const Duration(milliseconds: 5),
      );
      await server.start(port: 0);
      base = server.url;
      final app2 = await feedFixture(upTo: 12);
      final list = await getJson(api('marks')) as List;
      expect(list.map((m) => (m as Map)['label']), ['first']);
      final overview = await getJson(api('overview')) as Map;
      expect(overview['eventCount'], 12);
      await app2.close();
    });

    test('unknown session, bad body', () async {
      expect(
        (await post(base.resolve('/api/sessions/nope/marks'), {
          'label': 'x',
        })).$1,
        404,
      );
      final app = await feedFixture(upTo: 3);
      final client = HttpClient();
      try {
        final request = await client.postUrl(api('marks'));
        request.write('not json');
        final response = await request.close();
        expect(response.statusCode, 400);
        await response.drain<void>();
      } finally {
        client.close();
      }
      await app.close();
    });
  });

  group('recording', () {
    late String id;

    setUp(() {
      final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
      File(p.join(dir.path, 'sample.chassis-trace.json'))
          .writeAsStringSync(fixture.readAsStringSync());
      id = 'file:sample.chassis-trace.json';
    });

    test('the same routes answer from a file', () async {
      Uri file(String path, [Map<String, String>? query]) => base
          .resolve('/api/sessions/$id/$path')
          .replace(queryParameters: query);
      final overview = await getJson(file('overview')) as Map;
      expect(overview['eventCount'], 90);
      final chain = await getJson(file('dispatches/13')) as Map;
      expect((chain['flow'] as Map)['error'], isTrue);
      final state =
          await getJson(file('state', {'vm': 'FoodSearchViewModel'})) as Map;
      expect((state['state'] as Map)['seq'], 49);
      final errors = await getJson(file('errors')) as Map;
      expect((errors['errors'] as List), hasLength(4));
      final events = await getJson(file('events', {'kind': 'custom'})) as Map;
      expect((events['events'] as List), hasLength(2));
      expect(events['live'], isFalse);
      // The model is cached: a second call is served without re-reading.
      expect(await server.modelById(id), same(await server.modelById(id)));
    });
  });

  group('api functions', () {
    test('EventQuery.parse defaults and errors', () {
      final q = EventQuery.parse(const {});
      expect(q.afterSeq, 0);
      expect(q.follow, isFalse);
      expect(q.idleMs, 3000);
      expect(q.timeoutMs, 60000);
      final full = EventQuery.parse(const {
        'afterSeq': '4',
        'kind': 'custom, eventSent',
        'vm': 'A#1',
        'dispatchId': '7',
        'from': '1',
        'to': '2',
        'limit': '5',
        'follow': 'true',
        'idle': '10',
        'timeout': '20',
      });
      expect(full.kinds, {TraceEventKind.custom, TraceEventKind.eventSent});
      expect(full.vm!.id, 1);
      expect(full.dispatchId, 7);
      expect(full.follow, isTrue);
      expect(full.idleMs, 10);
      expect(
        () => EventQuery.parse(const {'idle': 'x'}),
        throwsA(isA<ApiError>()),
      );
    });

    test('wantsText', () {
      expect(wantsText('text/plain', const {}), isTrue);
      expect(wantsText('application/json', const {}), isFalse);
      expect(wantsText(null, const {}), isFalse);
      expect(wantsText(null, const {'format': 'text'}), isTrue);
      expect(wantsText('text/plain', const {'format': 'json'}), isFalse);
    });
  });
}
