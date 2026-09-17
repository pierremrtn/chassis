// The chassis viewer: `dart run chassis_devtools:viewer [options] [traces...]`
//
// Serves the viewer UI, accepts live sessions from apps using `LiveSink`,
// persists them under ~/.chassis/traces, and lists them with any trace
// files given as arguments.
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:chassis_devtools/chassis_devtools.dart';

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'port',
      abbr: 'p',
      defaultsTo: '9137',
      help: 'Port to listen on.',
    )
    ..addOption(
      'host',
      defaultsTo: '127.0.0.1',
      help: 'Address to bind. Use 0.0.0.0 to accept devices on your network.',
    )
    ..addOption(
      'traces-dir',
      help:
          'Where live sessions are recorded and listed from.\n'
          '(default: ~/.chassis/traces)',
    )
    ..addOption(
      'max-recordings',
      defaultsTo: '30',
      help: 'How many recordings to keep, newest first (0: no bound).',
    )
    ..addOption(
      'max-size',
      defaultsTo: '200',
      help: 'Total size of the recordings kept, in MB (0: no bound).',
    )
    ..addOption(
      'map',
      help:
          'The static map to serve (chassis_map.json from chassis_builder).\n'
          '(default: ./chassis_map.json when it exists)',
    )
    ..addOption(
      'ui-dir',
      help: 'Serve the viewer UI from this build directory.',
    )
    ..addFlag(
      'persist',
      defaultsTo: true,
      help: 'Record live sessions to disk.',
    )
    ..addFlag('open', defaultsTo: true, help: 'Open the viewer in the browser.')
    ..addFlag(
      'adb-reverse',
      defaultsTo: true,
      help:
          'Run `adb reverse tcp:<port> tcp:<port>` for every connected '
          'Android device, so apps on a physical device reach this machine '
          'through 127.0.0.1 (needs adb on PATH; skipped otherwise).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (e) {
    stderr.writeln(e.message);
    stderr.writeln(parser.usage);
    exitCode = 64;
    return;
  }
  if (args.flag('help')) {
    stdout.writeln(
      'Usage: dart run chassis_devtools:viewer [options] [trace files]',
    );
    stdout.writeln(parser.usage);
    return;
  }

  final port = int.tryParse(args.option('port')!);
  if (port == null) {
    stderr.writeln('--port must be a number');
    exitCode = 64;
    return;
  }
  final traces = <File>[];
  for (final path in args.rest) {
    final file = File(path);
    if (!file.existsSync()) {
      stderr.writeln('trace file not found: $path');
      exitCode = 66;
      return;
    }
    traces.add(file);
  }
  final maxRecordings = int.tryParse(args.option('max-recordings')!);
  final maxSizeMb = int.tryParse(args.option('max-size')!);
  if (maxRecordings == null || maxSizeMb == null) {
    stderr.writeln('--max-recordings and --max-size must be numbers');
    exitCode = 64;
    return;
  }
  final tracesDir = args.option('traces-dir');
  final uiDir = args.option('ui-dir');
  final mapPath =
      args.option('map') ??
      (File('chassis_map.json').existsSync() ? 'chassis_map.json' : null);

  final server = DevtoolsServer(
    store: TraceStore(
      directory: tracesDir == null
          ? defaultTracesDirectory()
          : Directory(tracesDir),
      files: traces,
      maxRecordings: maxRecordings,
      maxBytes: maxSizeMb * 1024 * 1024,
    ),
    uiDirectory: uiDir == null ? await packagedUiDirectory() : Directory(uiDir),
    persist: args.flag('persist'),
    mapFile: mapPath == null ? null : File(mapPath),
  );
  try {
    await server.start(host: args.option('host')!, port: port);
  } on SocketException catch (e) {
    stderr.writeln(
      'could not bind ${args.option('host')}:$port — ${e.message}',
    );
    stderr.writeln('Another viewer running? Pick a port with --port.');
    exitCode = 69;
    return;
  }

  stdout
    ..writeln('chassis viewer  ${server.url}')
    ..writeln('apps connect to ws://${args.option('host')}:$port/ws/app')
    ..writeln(
      'recordings      '
      '${server.persist ? '${server.store.directory?.path} '
                '(${server.store.policyDescription})' : '(persistence off)'}',
    )
    ..writeln(
      'static map      '
      '${mapPath ?? '(none — only what the app does shows on the map; '
              'run from the app directory, pass --map, or enable '
              'chassis_builder:chassis_map, see chassis_builder/MAP_FORMAT.md)'}',
    )
    ..writeln('press Ctrl+C to stop');

  if (args.flag('adb-reverse')) await _adbReverse(port);
  if (args.flag('open')) _openBrowser(server.url);

  final done = ProcessSignal.sigint.watch().first;
  await done;
  stdout.writeln('\nstopping…');
  await server.stop();
}

void _openBrowser(Uri url) {
  final command = Platform.isMacOS
      ? 'open'
      : Platform.isWindows
      ? 'start'
      : 'xdg-open';
  try {
    Process.start(
      command,
      [url.toString()],
      mode: ProcessStartMode.detached,
      runInShell: Platform.isWindows,
    );
  } catch (_) {
    // No browser launcher: the URL is printed above.
  }
}

/// Forwards [port] from every connected Android device to this machine, so
/// `LiveSink.localhost()` works unchanged on a physical device. Best
/// effort: no adb, no device, or an adb error only prints a note.
Future<void> _adbReverse(int port) async {
  final ProcessResult devices;
  try {
    devices = await Process.run('adb', ['devices']);
  } on ProcessException {
    return; // adb not installed: nothing to do.
  }
  if (devices.exitCode != 0) return;
  final serials = <String>[
    for (final line in const LineSplitter().convert('${devices.stdout}'))
      if (RegExp(r'^\S+\s+device$').hasMatch(line.trim()))
        line.trim().split(RegExp(r'\s+')).first,
  ];
  for (final serial in serials) {
    final result = await Process.run('adb', [
      '-s',
      serial,
      'reverse',
      'tcp:$port',
      'tcp:$port',
    ]);
    if (result.exitCode == 0) {
      stdout.writeln(
        'android device  $serial · adb reverse tcp:$port in place '
        '(the app reaches this viewer through 127.0.0.1)',
      );
    } else {
      stdout.writeln(
        'android device  $serial · adb reverse failed: '
        '${'${result.stderr}'.trim()}',
      );
    }
  }
}
