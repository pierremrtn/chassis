// Replays a recorded trace into the viewer as if an app were sending it
// live: `dart run chassis_devtools:replay path/to/trace [--speed 1] [--loop]`.
//
// Useful to demo or develop the viewer without a device: the events are
// streamed through a `LiveSink` with their original timing (scaled by
// --speed), under a fresh session id so each run is a new session.
import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_trace/chassis_trace.dart';

Future<void> runReplay(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'url',
      defaultsTo: 'ws://127.0.0.1:9137/ws/app',
      help: 'Viewer app endpoint.',
    )
    ..addOption(
      'speed',
      defaultsTo: '1',
      help: 'Playback speed multiplier (0 = as fast as possible).',
    )
    ..addOption('app', help: 'Override the session app label.')
    ..addFlag(
      'loop',
      negatable: false,
      help: 'Replay forever (new session each round).',
    )
    ..addFlag(
      'keep-id',
      negatable: false,
      help: 'Keep the trace\'s session id (resume semantics).',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final args = parser.parse(arguments);
  if (args.flag('help') || args.rest.isEmpty) {
    stdout.writeln(
      'Usage: dart run chassis_devtools:replay <trace file> [options]',
    );
    stdout.writeln(parser.usage);
    return;
  }
  final file = File(args.rest.first);
  if (!file.existsSync()) {
    stderr.writeln('trace file not found: ${file.path}');
    exitCode = 66;
    return;
  }
  final trace = TraceCodec.decode(file.readAsStringSync());
  final speed = double.tryParse(args.option('speed')!) ?? 1;
  final uri = Uri.parse(args.option('url')!);

  var round = 0;
  do {
    round++;
    final header = TraceHeader(
      id: args.flag('keep-id')
          ? trace.header.id
          : '${trace.header.id}-replay-$round-${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}',
      startedAt: DateTime.now().toUtc(),
      app: args.option('app') ?? trace.header.app,
      environment: trace.header.environment,
      device: trace.header.device ?? 'replay',
      platform: trace.header.platform,
      debug: trace.header.debug,
      recorder: trace.header.recorder,
      labels: {...trace.header.labels, 'replay': file.path},
      handlers: trace.header.handlers,
      staticMap: trace.header.staticMap,
    );
    final sink = LiveSink(uri, onStatus: (s) => stdout.writeln('[replay] $s'));
    sink.start(header);
    stdout.writeln(
      '[replay] round $round · ${trace.events.length} events → $uri',
    );
    var lastT = 0;
    for (final event in trace.events) {
      if (speed > 0) {
        final delta = event.t - lastT;
        if (delta > 0) {
          await Future<void>.delayed(
            Duration(microseconds: (delta / speed).round()),
          );
        }
      }
      lastT = event.t;
      sink.add(event);
    }
    // Give the socket a moment to drain, then close cleanly.
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await sink.close();
    stdout.writeln('[replay] done');
    if (args.flag('loop')) {
      await Future<void>.delayed(const Duration(seconds: 2));
    }
  } while (args.flag('loop'));
}
