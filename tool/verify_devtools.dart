// Verify the prepared distribution with a private install home, leaving the
// user's globally installed tools untouched. No Flutter imports or tooling.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'devtools.dart' as workflows;

Future<void> main() async {
  final root = File.fromUri(Platform.script).parent.parent;
  final prepared = Directory('${root.path}/build/devtools');
  if (!File('${prepared.path}/chassis_devtools/lib/src/server/embedded_ui.dart')
      .existsSync()) {
    throw StateError('Run dart run tool/devtools.dart package first.');
  }
  final tmp = Directory.systemTemp.createTempSync('chassis_install_check_');
  final packages = Directory('${tmp.path}/packages');
  final cli = Directory('${packages.path}/chassis_devtools');
  final environment = {
    'DART_DATA_HOME': '${tmp.path}/dart-data',
    'FLUTTER_ROOT': ''
  };
  Process? server;
  WebSocket? app;
  final http = HttpClient();
  try {
    await workflows.copyTree(prepared, packages);
    // The new trace package may not be on pub.dev yet. Only this disposable
    // installation uses a path dependency; the prepared manifests stay hosted.
    final manifest = File('${cli.path}/pubspec.yaml');
    await manifest.writeAsString((await manifest.readAsString()).replaceFirst(
        RegExp(r'  chassis_trace: [^\n]+'),
        '  chassis_trace:\n    path: ../chassis_trace'));
    await command(
        Platform.resolvedExecutable, ['pub', 'get'], cli.path, environment);
    final config = jsonDecode(
        await File('${cli.path}/.dart_tool/package_config.json')
            .readAsString()) as Map;
    final names = [
      for (final p in config['packages'] as List) (p as Map)['name']
    ];
    check(!names.contains('flutter') && !names.contains('chassis_telemetry'),
        'CLI must resolve without Flutter');
    await command(
        Platform.resolvedExecutable,
        ['install', 'chassis_devtools@{path: ${cli.path}}'],
        tmp.path,
        environment);
    final installed = File(
        '${environment['DART_DATA_HOME']}/install/bin/chassis-devtools${Platform.isWindows ? '.exe' : ''}');
    check(installed.existsSync(),
        'dart install did not produce ${installed.path}');
    // Prove the executable is independent of the source checkout and assets.
    await packages.rename('${tmp.path}/sources-hidden');
    final help =
        await command(installed.path, ['--help'], tmp.path, environment);
    check(help.contains('Chassis DevTools'), 'Installed CLI help is missing');
    server = await Process.start(
        installed.path,
        [
          'viewer',
          '--port',
          '0',
          '--no-open',
          '--no-adb-reverse',
          '--no-persist',
          '--traces-dir',
          '${tmp.path}/traces',
        ],
        workingDirectory: tmp.path,
        environment: environment);
    final ready = Completer<Uri>();
    server.stderr.transform(utf8.decoder).listen(stderr.write);
    server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen((line) {
      final match = RegExp(r'^chassis viewer\s+(http://\S+)').firstMatch(line);
      if (match != null && !ready.isCompleted)
        ready.complete(Uri.parse(match[1]!));
    });
    unawaited(server.exitCode.then((code) {
      if (!ready.isCompleted)
        ready.completeError(StateError('Viewer exited $code before startup'));
    }));
    final base = await ready.future.timeout(const Duration(seconds: 20));
    Future<String> get(String path) async {
      final response = await (await http.getUrl(base.resolve(path))).close();
      check(
          response.statusCode == 200, '$path returned ${response.statusCode}');
      return utf8.decodeStream(response);
    }

    final html = await get('/');
    check(html.contains('id="root"'), 'Installed viewer served a placeholder');
    final script = RegExp(r'<script[^>]+src="([^"]+)"').firstMatch(html)?[1];
    check(script != null, 'Built JavaScript is missing from index.html');
    check((await get(script!)).length > 1000, 'Embedded JavaScript is empty');
    check((await get('/session/example')).contains('id="root"'),
        'Session deep link is broken');
    final sample = jsonDecode(await get('/sample.chassis-trace.json')) as Map;
    final session = {...(sample['session'] as Map), 'id': 'install-smoke'};
    app = await WebSocket.connect(
        base.replace(scheme: 'ws', path: '/ws/app').toString());
    app.add(jsonEncode(
        {'format': 'chassis-trace', 'version': 1, 'session': session}));
    app.add(jsonEncode((sample['events'] as List).first));
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (true) {
      final sessions = jsonDecode(await get('/api/sessions')) as List;
      if (sessions.any((s) => (s as Map)['eventCount'] == 1)) break;
      check(DateTime.now().isBefore(deadline), 'Live event did not arrive');
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final overview = await command(
        installed.path,
        [
          'query',
          '--server',
          base.toString(),
          '--session',
          'install-smoke',
          '--format',
          'json',
          'overview',
        ],
        tmp.path,
        environment);
    check((jsonDecode(overview) as Map)['eventCount'] == 1,
        'Installed query could not inspect the live session');
    stdout.writeln(
        'PASS: Dart-only resolution, isolated dart install, UI and sample assets, deep links, live socket, and query CLI.');
  } finally {
    await app?.close();
    if (server != null) {
      server.kill(ProcessSignal.sigint);
      try {
        await server.exitCode.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        server.kill();
        await server.exitCode;
      }
    }
    http.close(force: true);
    await tmp.delete(recursive: true);
  }
}

void check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<String> command(String executable, List<String> args, String directory,
    Map<String, String> environment) async {
  final result = await Process.run(executable, args,
      workingDirectory: directory, environment: environment);
  if (result.exitCode != 0)
    throw StateError(
        '$executable ${args.join(' ')}\n${result.stdout}\n${result.stderr}');
  return result.stdout as String;
}
