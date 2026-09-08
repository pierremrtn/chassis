// The query CLI: `dart run chassis_devtools:query [options] <command>`.
//
// Asks a running chassis app (through the viewer server started by
// `dart run chassis_devtools:viewer`) or a recorded trace (`--file`) what
// happened: session digest, events after a cursor, the chain of a
// dispatch, a ViewModel's state, errors, the architecture map. Compact
// text by default, `--format json` for machines. See `--help`.
import 'dart:io';

import 'package:chassis_devtools/src/cli/query_cli.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await runQuery(
    arguments,
    out: stdout,
    err: stderr,
    environment: Platform.environment,
  );
}
