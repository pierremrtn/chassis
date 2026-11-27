import 'dart:io';

import 'package:chassis_devtools/src/cli/query_cli.dart';
import 'package:chassis_devtools/src/cli/replay_cli.dart';
import 'package:chassis_devtools/src/cli/viewer_cli.dart';

/// Installed entry point; the existing bin scripts remain source shortcuts.
Future<void> main(List<String> arguments) async {
  if (arguments.firstOrNull case '--help' || '-h') {
    stdout.writeln('''Chassis DevTools

Usage: chassis-devtools [viewer options]
       chassis-devtools viewer [options] [trace files]
       chassis-devtools query [options] <command>
       chassis-devtools replay <trace file> [options]

With no subcommand, starts the local viewer.
Use <subcommand> --help for its options.''');
    return;
  }
  switch (arguments.firstOrNull) {
    case 'query':
      exitCode = await runQuery(
        arguments.skip(1).toList(),
        out: stdout,
        err: stderr,
        environment: Platform.environment,
      );
    case 'replay':
      await runReplay(arguments.skip(1).toList());
    case 'viewer':
      await runViewer(arguments.skip(1).toList());
    default:
      await runViewer(arguments);
  }
}
