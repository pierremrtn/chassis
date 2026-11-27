// The query CLI: argument parsing, session resolution, every command
// against a server (fed with the sample trace) and against a file, exit
// codes — through `runQuery` (no process), plus a spawned
// `dart run chassis_devtools:query` end to end.
import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_devtools/src/cli/query_cli.dart';
import 'package:chassis_devtools/src/cli/query_client.dart';
import 'package:chassis_trace/chassis_trace.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final File fixture = File(
  '../chassis_trace/test/fixtures/sample.chassis-trace.json',
);
final File todoMap = File('../examples/todo/chassis_map.json');

class Run({
  required final int code,
  required final String out,
  required final String err,
}) {
  List<String> get lines => out.trimRight().split('\n');
  Object? get json => jsonDecode(out);
}

Future<Run> query(
  List<String> args, {
  Map<String, String> env = const {},
}) async {
  final out = StringBuffer();
  final err = StringBuffer();
  final code = await runQuery(args, out: out, err: err, environment: env);
  return Run(code: code, out: out.toString(), err: err.toString());
}

void main() {
  late Trace trace;
  setUpAll(() => trace = TraceCodec.decode(fixture.readAsStringSync()));

  group('parsing', () {
    test('durations and times', () {
      expect(parseDuration('30s'), const Duration(seconds: 30));
      expect(parseDuration('2.5s'), const Duration(milliseconds: 2500));
      expect(parseDuration('250ms'), const Duration(milliseconds: 250));
      expect(parseDuration('2min'), const Duration(minutes: 2));
      expect(parseDuration('90'), const Duration(seconds: 90));
      expect(() => parseDuration('soon'), throwsFormatException);
      expect(parseTime('4430000'), 4430000);
      expect(parseTime('4.43s'), 4430000);
      expect(parseTime('250ms'), 250000);
      expect(parseTime('00:04.430'), 4430000);
      expect(parseTime('01:00:04.43'), 3604430000);
      expect(() => parseTime('later'), throwsFormatException);
    });

    test('usage and help', () async {
      final none = await query([]);
      expect(none.code, QueryExit.usage);
      expect(none.err, contains('Usage: dart run chassis_devtools:query'));
      final help = await query(['--help']);
      expect(help.code, QueryExit.ok);
      expect(help.out, contains('Commands:'));
      final command = await query(['events', '--help']);
      expect(command.code, QueryExit.ok);
      expect(command.out, contains('--after-seq'));
      final bogus = await query(['bogus']);
      expect(bogus.code, QueryExit.usage);
      final badOption = await query(['--nope', 'overview']);
      expect(badOption.code, QueryExit.usage);
      expect(badOption.err, contains('Could not find an option named'));
      final badFormat = await query(['--format', 'xml', 'overview']);
      expect(badFormat.code, QueryExit.usage);
    });
  });

  group('file mode', () {
    List<String> file(List<String> rest) => ['--file', fixture.path, ...rest];

    test(
      'map uses the recorded architecture unless --map overrides it',
      () async {
        final tmp = Directory.systemTemp.createTempSync('chassis_embedded_map');
        addTearDown(() => tmp.deleteSync(recursive: true));
        final recorded = File(p.join(tmp.path, 'recorded.json'));
        recorded.writeAsStringSync(
          TraceCodec.encodeJson(
            Trace(
              header: TraceHeader(
                id: 'embedded',
                startedAt: DateTime.now(),
                staticMap: {
                  'format': 'chassis-map',
                  'version': 1,
                  'nodes': [
                    {
                      'id': 'vm:Offline',
                      'kind': 'viewModel',
                      'name': 'Offline',
                    },
                  ],
                  'edges': [],
                },
              ),
              events: [],
            ),
          ),
        );
        final args = ['--file', recorded.path, '--format', 'json'];
        final embedded = await query([...args, 'map']);
        expect(embedded.code, 0);
        expect((embedded.json as Map)['hasStaticMap'], isTrue);
        expect(
          ((embedded.json as Map)['nodes'] as List).single['id'],
          'vm:Offline',
        );
        final override = await query([...args, '--map', todoMap.path, 'map']);
        expect(override.code, 0);
        expect(
          (override.json as Map)['nodes'],
          isNot(contains(containsPair('id', 'vm:Offline'))),
        );
      },
    );

    test('overview', () async {
      final run = await query(file(['overview']));
      expect(run.code, 0);
      expect(run.lines.first, startsWith('session sample · evolveme'));
      final json = await query([
        '--format',
        'json',
        ...file(['overview']),
      ]);
      expect((json.json as Map)['eventCount'], 90);
    });

    test('events: filters, default cap, cursor trailer', () async {
      final all = await query(file(['events']));
      expect(all.lines, hasLength(90));
      final capped = await query(file(['events', '--limit', '2']));
      expect(capped.lines, hasLength(3));
      expect(capped.lines.last, '… more events — continue with --after-seq 2');
      final next = await query(
        file(['events', '--after-seq', '2', '--limit', '2']),
      );
      expect(next.lines.first, startsWith('#3 '));
      final kinds = await query(
        file(['events', '--kind', 'custom', '--format', 'json']),
      );
      expect(kinds.code, 0);
      final vm = await query(
        file(['events', '--vm', 'WeightViewModel#2', '--kind', 'dispatchSent']),
      );
      expect(vm.lines.map((l) => l.split(' ').first), ['#53', '#59']);
      final flow = await query(file(['events', '--dispatch', '3']));
      expect(flow.lines, hasLength(4));
      final since = await query(file(['events', '--since', '100ms']));
      expect(since.lines.first, startsWith('#70 '));
      final window = await query(
        file(['events', '--from', '7.613ms', '--to', '7803']),
      );
      expect(window.lines, hasLength(5));
      final badKind = await query(file(['events', '--kind', 'nope']));
      expect(badKind.code, QueryExit.usage);
      expect(badKind.err, contains('unknown kind "nope"'));
      final badSeq = await query(file(['events', '--after-seq', 'x']));
      expect(badSeq.code, QueryExit.usage);
      final follow = await query(file(['events', '--follow']));
      expect(follow.code, QueryExit.usage);
      expect(follow.err, contains('--follow needs a running viewer server'));
    });

    test('dispatch, state, errors', () async {
      final chain = await query(file(['dispatch', '#3']));
      expect(
        chain.lines.first,
        startsWith('flow #3 · command · LogMealCommand'),
      );
      expect((await query(file(['dispatch', '99']))).code, QueryExit.noSession);
      expect((await query(file(['dispatch']))).code, QueryExit.usage);
      expect((await query(file(['dispatch', 'x']))).code, QueryExit.usage);

      final state = await query(
        file(['state', 'JournalViewModel', '--at-seq', '18', '--diff']),
      );
      expect(state.out, contains("~ lastLoggedId: null → '8f21-b0'"));
      final byT = await query(
        file(['state', 'WeightViewModel', '--at', '286100']),
      );
      expect(byT.lines[1], startsWith('state #57 '));
      final byClock = await query(
        file(['state', 'WeightViewModel', '--at', '00:00.286']),
      );
      expect(byClock.lines[1], startsWith('state #52 '));
      final json = await query([
        '--format',
        'json',
        ...file(['state', 'JournalViewModel']),
      ]);
      expect(((json.json as Map)['state'] as Map)['seq'], 81);
      expect((await query(file(['state', 'Nope']))).code, QueryExit.noSession);
      expect(
        (await query(file(['state', 'A', '--at-seq', '1', '--at', '2']))).code,
        QueryExit.usage,
      );

      final errors = await query(file(['errors', '--after-seq', '70']));
      expect(errors.lines.first, startsWith('#82 '));
      expect((await query(file(['errors']))).lines.first, startsWith('#70 '));
    });

    test('export writes a filtered document', () async {
      final tmp = Directory.systemTemp.createTempSync('chassis_cli');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final out = p.join(tmp.path, 'sub', 'tail.chassis-trace.json');
      final run = await query(
        file(['export', '--out', out, '--after-seq', '80']),
      );
      expect(run.code, 0);
      expect(run.out.trim(), 'wrote $out (10 events)');
      final written = TraceCodec.decode(File(out).readAsStringSync());
      expect(written.header.id, 'sample');
      expect(written.events.map((e) => e.seq).first, 81);
      final window = await query([
        '--format',
        'json',
        ...file(['export', '--out', out, '--from', '7613', '--to', '7803']),
      ]);
      expect((window.json as Map)['events'], 5);
    });

    test('map and describe', () async {
      final observed = await query(file(['map', '--kind', 'handler']));
      expect(observed.lines.first, startsWith('(observed only'));
      expect(observed.lines, hasLength(9));
      final merged = await query([
        ...file(['--map', todoMap.path, 'map']),
      ]);
      expect(merged.out, contains('TodoViewModel'));
      expect(merged.out, contains('JournalViewModel'));
      final node = await query(file(['describe', 'LogMealCommand']));
      expect(node.lines.first, 'LogMealCommand · command');
      expect(node.out, contains('registry → LogMealHandler (command)'));
      final byId = await query(file(['describe', 'handler:LogMealHandler']));
      expect(byId.lines.first, 'LogMealHandler · handler');
      final unknown = await query(file(['describe', 'Meal']));
      expect(unknown.code, QueryExit.noSession);
      expect(unknown.err, contains('did you mean: LogMealCommand'));
      final badKind = await query(file(['map', '--kind', 'thing']));
      expect(badKind.code, QueryExit.usage);
      final json = await query([
        '--format',
        'json',
        ...file(['describe', 'SearchFoodHandler']),
      ]);
      expect((json.json as Map)['kind'], 'handler');
      expect(((json.json as Map)['stats'] as Map)['dispatches'], 5);
    });

    test('the static map alone, without a server', () async {
      final run = await query([
        '--server',
        'http://127.0.0.1:1',
        '--map',
        todoMap.path,
        'map',
        '--kind',
        'vm',
      ]);
      expect(run.code, 0);
      expect(run.lines, ['ViewModels', startsWith('  TodoViewModel')]);
      final node = await query([
        '--server',
        'http://127.0.0.1:1',
        '--map',
        todoMap.path,
        'describe',
        'ToggleTodoHandler',
      ]);
      expect(node.code, 0);
      expect(
        node.out,
        contains('source lib/application/todo_handlers.dart:38'),
      );
      final none = await query([
        '--server',
        'http://127.0.0.1:1',
        '--map',
        '/nope.json',
        'map',
      ]);
      expect(none.code, QueryExit.badFile);
    });

    test('server-only commands refuse a file', () async {
      for (final command in [
        ['sessions'],
        ['mark', 'x'],
      ]) {
        final run = await query(file(command));
        expect(run.code, QueryExit.usage);
        expect(run.err, contains('needs a running viewer server'));
      }
    });

    test('unreadable files', () async {
      expect(
        (await query(['--file', '/nope', 'overview'])).code,
        QueryExit.badFile,
      );
      final tmp = Directory.systemTemp.createTempSync('chassis_cli');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bad = File(p.join(tmp.path, 'bad.json'))
        ..writeAsStringSync('{"format":"x"}');
      final run = await query(['--file', bad.path, 'overview']);
      expect(run.code, QueryExit.badFile);
      expect(run.err, contains('cannot read'));
    });
  });

  group('server mode', () {
    late Directory tmp;
    late DevtoolsServer server;
    late String url;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('chassis_cli');
      server = DevtoolsServer(
        store: TraceStore(directory: Directory(p.join(tmp.path, 'traces'))),
        broadcastLatency: const Duration(milliseconds: 5),
        mapFile: todoMap,
      );
      await server.start(port: 0);
      url = server.url.toString();
    });

    tearDown(() async {
      await server.stop();
      tmp.deleteSync(recursive: true);
    });

    Future<WebSocket> feed(TraceHeader header, {int? upTo}) async {
      final app = await WebSocket.connect(
        '${server.url.replace(scheme: 'ws')}ws/app',
      );
      app.add(TraceCodec.encodeHeaderLine(header));
      for (final event in trace.events) {
        if (upTo != null && event.seq > upTo) break;
        app.add(TraceCodec.encodeEventLine(event));
      }
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return app;
    }

    List<String> on(List<String> rest) => ['--server', url, ...rest];

    test('no server', () async {
      final run = await query(['--server', 'http://127.0.0.1:1', 'overview']);
      expect(run.code, QueryExit.noServer);
      expect(
        run.err,
        contains('start one with: dart run chassis_devtools:viewer'),
      );
      final env = await query(
        ['overview'],
        env: {'CHASSIS_VIEWER_URL': 'http://127.0.0.1:1'},
      );
      expect(env.code, QueryExit.noServer);
      expect(env.err, contains('http://127.0.0.1:1'));
    });

    test('no sessions', () async {
      final list = await query(on(['sessions']));
      expect(list.code, 0);
      expect(list.out, contains('(no sessions'));
      final overview = await query(on(['overview']));
      expect(overview.code, QueryExit.noSession);
      expect(overview.err, contains('no sessions'));
    });

    test('sessions and resolution', () async {
      final app = await feed(trace.header);
      final list = await query(on(['sessions']));
      expect(list.code, 0);
      expect(list.lines.first, startsWith('* sample'));
      expect(list.lines.first, contains('live'));
      expect(list.lines.first, contains('90 events'));
      expect(list.lines.last, '* = default session');
      final json = await query(on(['--format', 'json', 'sessions']));
      expect(((json.json as List).single as Map)['id'], 'sample');

      // A second connected app: ambiguous.
      final other = await feed(
        TraceHeader(
          id: 'other',
          startedAt: DateTime.utc(2026, 9, 1),
          app: 'other',
        ),
        upTo: 3,
      );
      final ambiguous = await query(on(['overview']));
      expect(ambiguous.code, QueryExit.noSession);
      expect(ambiguous.err, contains('2 apps are connected'));
      expect(ambiguous.err, contains('  other  other (live)'));
      final explicit = await query(on(['--session', 'other', 'overview']));
      expect(explicit.code, 0);
      expect(explicit.lines.first, startsWith('session other · other'));
      final unknown = await query(on(['--session', 'nope', 'overview']));
      expect(unknown.code, QueryExit.noSession);
      expect(unknown.err, contains('unknown session "nope"; known:'));
      await other.close();
      await app.close();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      // Nothing connected: the most recent session.
      final recent = await query(on(['overview']));
      expect(recent.code, 0);
      expect(recent.lines.first, startsWith('session other'));
    });

    test(
      'overview, events, dispatch, state, errors through the server',
      () async {
        final app = await feed(trace.header);
        final overview = await query(on(['overview']));
        expect(overview.code, 0);
        expect(overview.lines.first, startsWith('session sample · evolveme'));
        final json = await query(on(['--format', 'json', 'overview']));
        expect((json.json as Map)['errorCount'], 4);
        expect((json.json as Map)['uncaughtErrorCount'], 2);

        final events = await query(
          on(['events', '--limit', '3', '--after-seq', '10']),
        );
        expect(events.lines.map((l) => l.split(' ').first), [
          '#11',
          '#12',
          '#13',
          '…',
        ]);
        expect(
          events.lines.last,
          '… more events — continue with --after-seq 13',
        );
        final since = await query(on(['events', '--since', '100ms']));
        expect(since.lines.first, startsWith('#70 '));
        final badKind = await query(on(['events', '--kind', 'nope']));
        expect(badKind.code, QueryExit.usage);

        final chain = await query(on(['dispatch', '13']));
        expect(
          chain.lines.first,
          startsWith('flow #13 · read · GetDailySummaryQuery'),
        );
        expect((await query(on(['dispatch', '99']))).code, QueryExit.noSession);

        final state = await query(
          on(['state', 'JournalViewModel', '--at-seq', '18', '--diff']),
        );
        expect(state.out, contains("~ lastLoggedId: null → '8f21-b0'"));
        final unknownVm = await query(on(['state', 'Nope']));
        expect(unknownVm.code, QueryExit.noSession);
        expect(unknownVm.err, contains('known: JournalViewModel#1'));

        final errors = await query(on(['errors', '--after-seq', '70']));
        expect(errors.lines.first, startsWith('#82 '));
        final errorsJson = await query(on(['--format', 'json', 'errors']));
        expect(((errorsJson.json as Map)['errors'] as List), hasLength(4));
        await app.close();
      },
    );

    test('mark, then follow the events after it', () async {
      final app = await feed(trace.header, upTo: 20);
      final mark = await query(on(['mark', 'before', 'the', 'tap']));
      expect(mark.code, 0);
      expect(
        mark.out.trim(),
        // The clock is estimated from the header's startedAt — hours for
        // this replayed fixture, minutes for a live app.
        matches(RegExp(r'^mark #20 \+[\d:]+\.\d{3} before the tap$')),
      );
      final json = await query(on(['--format', 'json', 'mark', 'x']));
      expect((json.json as Map)['seq'], 20);

      final pending = query(
        on([
          'events',
          '--after-seq',
          '20',
          '--follow',
          '--idle',
          '150ms',
          '--timeout',
          '5s',
        ]),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      for (final seq in [21, 22]) {
        app.add(TraceCodec.encodeEventLine(trace.events[seq - 1]));
      }
      final followed = await pending;
      expect(followed.code, 0);
      expect(followed.lines.map((l) => l.split(' ').first), ['#21', '#22']);

      final timeout = await query(
        on([
          'events',
          '--after-seq',
          '22',
          '--follow',
          '--idle',
          '50ms',
          '--timeout',
          '150ms',
        ]),
      );
      expect(timeout.code, 0);
      expect(timeout.out.trim(), '(no events)');
      await app.close();
    });

    test('map and describe merge the server map with the session', () async {
      final app = await feed(trace.header);
      final map = await query(on(['map', '--kind', 'vm']));
      expect(map.code, 0);
      expect(map.out, contains('TodoViewModel'));
      expect(map.out, contains('JournalViewModel'));
      expect(map.out, isNot(contains('observed only')));
      final node = await query(on(['describe', 'LogMealCommand']));
      expect(node.out, contains('registry → LogMealHandler (command)'));
      expect(node.out, contains('presence not in the static map · observed'));
      final grep = await query(on(['map', '--grep', 'todo']));
      expect(grep.out, isNot(contains('JournalViewModel')));
      await app.close();
    });

    test('export from the server, default file name', () async {
      final app = await feed(trace.header);
      final cwd = Directory.current;
      final tmpCwd = Directory.systemTemp.createTempSync('chassis_export');
      Directory.current = tmpCwd;
      try {
        final run = await query(on(['export', '--after-seq', '85']));
        expect(run.code, 0);
        expect(run.out.trim(), 'wrote sample.chassis-trace.json (5 events)');
        final written = TraceCodec.decode(
          File(p.join(tmpCwd.path, 'sample.chassis-trace.json'))
              .readAsStringSync(),
        );
        expect(written.events.map((e) => e.seq), [86, 87, 88, 89, 90]);
      } finally {
        Directory.current = cwd;
        tmpCwd.deleteSync(recursive: true);
      }
      await app.close();
    });

    test('a recording is queried by its file id', () async {
      final dir = Directory(p.join(tmp.path, 'traces'))..createSync();
      File(p.join(dir.path, 'old.chassis-trace.json'))
          .writeAsStringSync(fixture.readAsStringSync());
      final list = await query(on(['sessions']));
      expect(list.lines.first, startsWith('* file:old.chassis-trace.json'));
      expect(list.lines.first, contains('recorded'));
      final overview = await query(
        on(['--session', 'file:old.chassis-trace.json', 'overview']),
      );
      expect(overview.code, 0);
      final mark = await query(
        on(['--session', 'file:old.chassis-trace.json', 'mark', 'later']),
      );
      expect(mark.code, 0);
      expect(mark.out, startsWith('mark #90 '));
    });

    test('end to end: dart run chassis_devtools:query', () async {
      final app = await feed(trace.header, upTo: 30);
      Future<ProcessResult> spawn(List<String> args) => Process.run('dart', [
        'run',
        'chassis_devtools:query',
        '--server',
        url,
        ...args,
      ]);
      final sessions = await spawn(['sessions']);
      expect(sessions.exitCode, 0, reason: '${sessions.stderr}');
      expect('${sessions.stdout}', startsWith('* sample'));
      final overview = await spawn(['overview']);
      expect(overview.exitCode, 0, reason: '${overview.stderr}');
      expect('${overview.stdout}', contains('ViewModels (3, 3 alive)'));
      final mark = await spawn(['mark', 'start']);
      expect(mark.exitCode, 0, reason: '${mark.stderr}');
      expect('${mark.stdout}', startsWith('mark #30 '));
      for (final seq in [31, 32, 33]) {
        app.add(TraceCodec.encodeEventLine(trace.events[seq - 1]));
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      final events = await spawn(['events', '--after-seq', '30']);
      expect(events.exitCode, 0, reason: '${events.stderr}');
      expect(
        '${events.stdout}'.trim().split('\n').map((l) => l.split(' ').first),
        ['#31', '#32', '#33'],
      );
      final chain = await spawn(['dispatch', '3']);
      expect(chain.exitCode, 0, reason: '${chain.stderr}');
      expect(
        '${chain.stdout}',
        startsWith('flow #3 · command · LogMealCommand'),
      );
      final errors = await spawn(['--format', 'json', 'errors']);
      expect(errors.exitCode, 0, reason: '${errors.stderr}');
      expect((jsonDecode('${errors.stdout}') as Map)['errors'], isEmpty);
      final none = await spawn(['--session', 'nope', 'overview']);
      expect(none.exitCode, QueryExit.noSession);
      await app.close();
    }, timeout: const Timeout(Duration(minutes: 3)));
  });
}
