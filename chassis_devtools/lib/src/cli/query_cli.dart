import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:chassis_devtools/src/cli/query_client.dart';
import 'package:chassis_devtools/src/server/session_summary.dart';
import 'package:chassis_trace/chassis_trace.dart';

// `dart run chassis_devtools:query [global options] <command> [options]`
//
// The agent's (and the human's) terminal channel to a running chassis app
// or a recorded trace: session digest, events from a cursor, the chain of
// a dispatch, a ViewModel's state, errors, the static map — compact text
// by default, JSON on request. Talks REST to the viewer server, or reads
// a trace file directly (`--file`).

/// Events shown by `events` when `--limit` is not given.
const int defaultEventLimit = 200;

/// Runs the CLI. Writes to [out] / [err]; returns the exit code.
Future<int> runQuery(
  List<String> arguments, {
  required StringSink out,
  required StringSink err,
  Map<String, String> environment = const {},
  HttpClient? httpClient,
}) async {
  final parser = _buildParser();
  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on FormatException catch (e) {
    err.writeln(e.message);
    err.writeln();
    err.writeln(_usage(parser));
    return QueryExit.usage;
  }
  if (args.flag('help') || args.command == null) {
    (args.command == null && !args.flag('help') ? err : out).writeln(
      _usage(parser),
    );
    return args.flag('help') ? QueryExit.ok : QueryExit.usage;
  }
  final command = args.command!;
  if (command.flag('help')) {
    out.writeln(_commandUsage(parser, command.name!));
    return QueryExit.ok;
  }
  final format = args.option('format')!;
  if (format != 'text' && format != 'json') {
    err.writeln('--format must be text or json');
    return QueryExit.usage;
  }
  final cli = _Query(
    args: args,
    command: command,
    json: format == 'json',
    out: out,
    err: err,
    environment: environment,
    httpClient: httpClient,
  );
  try {
    return await cli.run();
  } on QueryFailure catch (e) {
    err.writeln(e.message);
    return e.exitCode;
  } on FormatException catch (e) {
    err.writeln(e.message);
    return QueryExit.usage;
  } finally {
    cli.close();
  }
}

// ── Arguments ────────────────────────────────────────────────────────────

ArgParser _buildParser() {
  final parser = ArgParser(usageLineLength: 80)
    ..addOption(
      'server',
      valueHelp: 'URL',
      help:
          'Viewer server (default $defaultServerUrl, or \$$serverUrlVariable).',
    )
    ..addOption(
      'file',
      valueHelp: 'PATH',
      help: 'Read a trace file instead of talking to a server.',
    )
    ..addOption(
      'session',
      valueHelp: 'ID',
      help:
          'Session to query (default: the single connected live session, '
          'else the most recent).',
    )
    ..addOption(
      'format',
      allowed: ['text', 'json'],
      defaultsTo: 'text',
      help: 'Output format.',
    )
    ..addOption(
      'map',
      valueHelp: 'PATH',
      help: 'Override the session map (fallback: ./chassis_map.json or server map).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

  ArgParser command(String name) {
    final p = ArgParser(usageLineLength: 80)
      ..addFlag('help', abbr: 'h', negatable: false, hide: true);
    parser.addCommand(name, p);
    return p;
  }

  command('sessions');
  command('overview');
  command('events')
    ..addOption(
      'after-seq',
      valueHelp: 'N',
      help: 'Only events after this seq (the cursor).',
    )
    ..addOption(
      'kind',
      valueHelp: 'k,k',
      help: 'Only these kinds (comma-separated).',
    )
    ..addOption(
      'vm',
      valueHelp: 'Type[#id]',
      help: 'Only this ViewModel (type, or one instance).',
    )
    ..addOption('dispatch', valueHelp: 'ID', help: 'Only this flow.')
    ..addOption(
      'since',
      valueHelp: '30s',
      help: 'Only the last so much of the session.',
    )
    ..addOption(
      'from',
      valueHelp: 'T',
      help: 'Only events at or after T (12.5s, 250ms, 00:04.430, or µs).',
    )
    ..addOption('to', valueHelp: 'T', help: 'Only events at or before T.')
    ..addOption(
      'limit',
      valueHelp: 'N',
      help: 'At most N events (default $defaultEventLimit).',
    )
    ..addFlag(
      'follow',
      negatable: false,
      help: 'Wait for events after the cursor (live session): returns once the app is idle.',
    )
    ..addOption(
      'idle',
      valueHelp: '3s',
      defaultsTo: '3s',
      help: 'With --follow: idle time that ends the wait.',
    )
    ..addOption(
      'timeout',
      valueHelp: '60s',
      defaultsTo: '60s',
      help: 'With --follow: maximum wait.',
    );
  command('dispatch');
  command('state')
    ..addOption(
      'at-seq',
      valueHelp: 'N',
      help: 'The state in force at this seq.',
    )
    ..addOption('at', valueHelp: 'T', help: 'The state in force at this time.')
    ..addFlag(
      'diff',
      negatable: false,
      help: 'Show the diff with the previous state.',
    );
  command(
    'errors',
  ).addOption('after-seq', valueHelp: 'N', help: 'Only errors after this seq.');
  command('map')
    ..addOption(
      'kind',
      valueHelp: 'vm|message|handler|port|impl',
      help: 'Only nodes of this kind.',
    )
    ..addOption(
      'grep',
      valueHelp: 'TEXT',
      help: 'Only nodes whose name contains TEXT.',
    );
  command('describe');
  command('export')
    ..addOption(
      'out',
      valueHelp: 'PATH',
      help: 'Output file (default ./<session>.chassis-trace.json).',
    )
    ..addOption(
      'after-seq',
      valueHelp: 'N',
      help: 'Only events after this seq.',
    )
    ..addOption('from', valueHelp: 'T', help: 'Only events at or after T.')
    ..addOption('to', valueHelp: 'T', help: 'Only events at or before T.');
  command('mark');
  return parser;
}

const Map<String, String> _commandHelp = {
  'sessions': 'live and recorded sessions',
  'overview': 'session digest',
  'events': 'events after a cursor, filtered',
  'dispatch': 'the causal chain of one flow: dispatch <dispatchId>',
  'state': 'a ViewModel\'s state: state <vm> [--at-seq N | --at T] [--diff]',
  'errors': 'every failed result or emission (with its chain) and every uncaught error',
  'map': 'the architecture map (static map + what the session observed)',
  'describe': 'one node of the map: describe <name|id>',
  'export': 'write the session as a .chassis-trace.json file',
  'mark': 'place a cursor on the live session: mark <label>',
};

String _usage(ArgParser parser) {
  final buffer = StringBuffer()
    ..writeln(
      'Usage: dart run chassis_devtools:query [options] <command> [command options]',
    )
    ..writeln()
    ..writeln(
      'Ask a running chassis app (through the viewer server) or a recorded trace',
    )
    ..writeln('what happened. Text by default; --format json for machines.')
    ..writeln()
    ..writeln('Options:')
    ..writeln(parser.usage)
    ..writeln()
    ..writeln('Commands:');
  for (final entry in _commandHelp.entries) {
    buffer.writeln('  ${entry.key.padRight(10)} ${entry.value}');
  }
  buffer
    ..writeln()
    ..writeln(
      'Run a command with --help for its options. Exit codes: 0 ok, 1 usage,',
    )
    ..writeln(
      '2 no server, 3 unknown or ambiguous session, 4 unreadable file.',
    );
  return buffer.toString().trimRight();
}

String _commandUsage(ArgParser parser, String name) {
  final command = parser.commands[name]!;
  final buffer = StringBuffer()
    ..writeln('Usage: dart run chassis_devtools:query [options] $name')
    ..writeln()
    ..writeln(_commandHelp[name]);
  if (command.options.length > 1) {
    buffer
      ..writeln()
      ..writeln('Command options:')
      ..writeln(command.usage);
  }
  return buffer.toString().trimRight();
}

// ── Time parsing ─────────────────────────────────────────────────────────

/// Parses a duration: `30s`, `2.5s`, `250ms`, `4min`, `90` (seconds).
Duration parseDuration(String text) {
  final match = RegExp(r'^\s*(\d+(?:\.\d+)?)\s*(ms|s|m|min|h)?\s*$')
      .firstMatch(text);
  if (match == null) {
    throw FormatException(
      'expected a duration like 30s, 250ms, or 2min, got "$text"',
    );
  }
  final value = double.parse(match.group(1)!);
  final unit = match.group(2) ?? 's';
  final us = switch (unit) {
    'ms' => value * 1000,
    's' => value * 1000000,
    'm' || 'min' => value * 60000000,
    'h' => value * 3600000000,
    _ => value,
  };
  return Duration(microseconds: us.round());
}

/// Parses a session time: `12.5s`, `250ms`, `00:04.430`, `00:01:04.430`,
/// or a bare integer (microseconds).
int parseTime(String text) {
  final trimmed = text.trim();
  final bare = int.tryParse(trimmed);
  if (bare != null) return bare;
  final clock = RegExp(r'^(?:(\d+):)?(\d+):(\d+)(?:\.(\d{1,3}))?$')
      .firstMatch(trimmed);
  if (clock != null) {
    final h = int.parse(clock.group(1) ?? '0');
    final m = int.parse(clock.group(2)!);
    final s = int.parse(clock.group(3)!);
    final ms = int.parse((clock.group(4) ?? '0').padRight(3, '0'));
    return ((h * 3600 + m * 60 + s) * 1000 + ms) * 1000;
  }
  try {
    return parseDuration(trimmed).inMicroseconds;
  } on FormatException {
    throw FormatException(
      'expected a time like 12.5s, 250ms, 00:04.430, or microseconds, got "$text"',
    );
  }
}

int? _intOption(ArgResults args, String name) {
  final raw = args.option(name);
  if (raw == null) return null;
  final value = int.tryParse(raw);
  if (value == null) {
    throw FormatException('--$name must be an integer, got "$raw"');
  }
  return value;
}

int? _timeOption(ArgResults args, String name) {
  final raw = args.option(name);
  return raw == null ? null : parseTime(raw);
}

// ── Execution ────────────────────────────────────────────────────────────

class _Query({
  required final ArgResults args,
  required final ArgResults command,
  required final bool json,
  required final StringSink out,
  required final StringSink err,
  required final Map<String, String> environment,
  final HttpClient? httpClient,
}) {
  QueryClient? _client;
  SessionModel? _fileModel;
  Trace? _fileTrace;

  bool get fromFile => args.option('file') != null;

  Uri get serverUrl => Uri.parse(
    args.option('server') ?? environment[serverUrlVariable] ?? defaultServerUrl,
  );

  QueryClient get client =>
      _client ??= QueryClient(server: serverUrl, httpClient: httpClient);

  void close() => _client?.close();

  Future<int> run() async {
    switch (command.name) {
      case 'sessions':
        return _sessions();
      case 'overview':
        return _overview();
      case 'events':
        return _events();
      case 'dispatch':
        return _dispatch();
      case 'state':
        return _state();
      case 'errors':
        return _errors();
      case 'map':
        return _map();
      case 'describe':
        return _describe();
      case 'export':
        return _export();
      case 'mark':
        return _mark();
    }
    throw StateError('unknown command ${command.name}');
  }

  // ── Sources ────────────────────────────────────────────────────────────

  /// The trace file given with `--file`, decoded once.
  Trace get fileTrace {
    if (_fileTrace != null) return _fileTrace!;
    final path = args.option('file')!;
    final file = File(path);
    if (!file.existsSync()) {
      throw QueryFailure(QueryExit.badFile, 'trace file not found: $path');
    }
    try {
      return _fileTrace = TraceCodec.decode(file.readAsStringSync());
    } on FormatException catch (e) {
      throw QueryFailure(QueryExit.badFile, 'cannot read $path: ${e.message}');
    } on FileSystemException catch (e) {
      throw QueryFailure(QueryExit.badFile, 'cannot read $path: ${e.message}');
    }
  }

  SessionModel get fileModel => _fileModel ??= SessionModel.build(fileTrace);

  void _requireServer(String what) {
    if (fromFile) {
      throw QueryFailure(
        QueryExit.usage,
        '$what needs a running viewer server (a trace file is static); '
        'drop --file',
      );
    }
  }

  /// The session to query on the server.
  Future<SessionSummary> _session() async =>
      resolveSession(await client.sessions(), args.option('session'));

  /// Runs a query route on the server and prints its reply; returns the
  /// exit code.
  Future<int> _serverQuery(
    String route, {
    Map<String, String> params = const {},
    String Function(String text)? decorate,
  }) async {
    final session = await _session();
    final reply = await client.query(
      session.id,
      route,
      params: params,
      text: !json,
    );
    return _print(reply, decorate: decorate);
  }

  int _print(ServerReply reply, {String Function(String text)? decorate}) {
    if (!reply.ok) {
      err.writeln(reply.errorMessage);
      return reply.status == 404 ? QueryExit.noSession : QueryExit.usage;
    }
    var body = reply.body.trimRight();
    if (!json && decorate != null) body = decorate(body);
    out.writeln(body);
    return QueryExit.ok;
  }

  void _emit(Object? jsonValue, String text) {
    out.writeln(json ? jsonEncode(jsonValue) : text);
  }

  // ── Commands ───────────────────────────────────────────────────────────

  Future<int> _sessions() async {
    _requireServer('sessions');
    final sessions = await client.sessions();
    if (json) {
      out.writeln(jsonEncode([for (final s in sessions) s.toJson()]));
      return QueryExit.ok;
    }
    if (sessions.isEmpty) {
      out.writeln(
        '(no sessions — run the app with a LiveSink, or open a trace file)',
      );
      return QueryExit.ok;
    }
    SessionSummary? preferred;
    try {
      preferred = resolveSession(sessions, null);
    } on QueryFailure {
      preferred = null;
    }
    for (final s in sessions) {
      final status = s.live
          ? 'live'
          : s.source == 'live'
          ? 'ended'
          : 'recorded';
      final who = [
        s.app,
        s.environment,
        s.device,
      ].whereType<String>().join(' · ');
      out.writeln(
        '${identical(s, preferred) ? '*' : ' '} ${s.id.padRight(36)} ${status.padRight(9)}'
        ' ${_isoSeconds(s.startedAt)}  ${'${s.eventCount} events'.padLeft(12)}'
        '  ${formatDuration(s.durationUs).padLeft(8)}'
        '${who.isEmpty ? '' : '  $who'}',
      );
    }
    if (preferred != null) out.writeln('* = default session');
    return QueryExit.ok;
  }

  Future<int> _overview() async {
    if (fromFile) {
      final overview = overviewOf(fileModel);
      _emit(overview.toJson(), renderOverview(overview));
      return QueryExit.ok;
    }
    return _serverQuery('overview');
  }

  Future<int> _events() async {
    final afterSeq = _intOption(command, 'after-seq') ?? 0;
    final limit = _intOption(command, 'limit') ?? defaultEventLimit;
    if (limit < 1) throw const FormatException('--limit must be positive');
    final dispatchId = _intOption(command, 'dispatch');
    var fromT = _timeOption(command, 'from');
    final toT = _timeOption(command, 'to');
    final kinds = command.option('kind');
    final vm = command.option('vm');
    final since = command.option('since');
    final follow = command.flag('follow');
    if (follow) _requireServer('--follow');
    if (kinds != null) {
      for (final name in kinds.split(',')) {
        try {
          TraceEventKind.parse(name.trim());
        } on FormatException {
          throw FormatException(
            'unknown kind "$name" (one of ${TraceEventKind.values.map((k) => k.name).join(', ')})',
          );
        }
      }
    }
    if (vm != null) VmSelector.parse(vm);

    String decorate(String text) => text.replaceFirstMapped(
      RegExp(r'… more events after seq (\d+)$'),
      (m) => '… more events — continue with --after-seq ${m.group(1)}',
    );

    if (fromFile) {
      if (since != null) {
        fromT = fileModel.endT - parseDuration(since).inMicroseconds;
      }
      final page = eventsWhere(
        fileModel,
        afterSeq: afterSeq,
        kinds: kinds == null
            ? null
            : {
                for (final k in kinds.split(','))
                  TraceEventKind.parse(k.trim()),
              },
        vm: vm == null ? null : VmSelector.parse(vm),
        dispatchId: dispatchId,
        fromT: fromT,
        toT: toT,
        limit: limit,
      );
      _emit({
        'sessionId': fileModel.header.id,
        'live': false,
        'lastSeq': fileModel.lastSeq,
        ...page.toJson(),
      }, decorate(renderEvents(fileModel, page)));
      return QueryExit.ok;
    }
    final session = await _session();
    if (since != null) {
      fromT = session.durationUs - parseDuration(since).inMicroseconds;
    }
    final params = {
      if (afterSeq > 0) 'afterSeq': '$afterSeq',
      if (kinds != null) 'kind': kinds,
      if (vm != null) 'vm': vm,
      if (dispatchId != null) 'dispatchId': '$dispatchId',
      if (fromT != null) 'from': '${fromT < 0 ? 0 : fromT}',
      if (toT != null) 'to': '$toT',
      'limit': '$limit',
      if (follow) ...{
        'follow': '1',
        'idle': '${parseDuration(command.option('idle')!).inMilliseconds}',
        'timeout':
            '${parseDuration(command.option('timeout')!).inMilliseconds}',
      },
    };
    final reply = await client.query(
      session.id,
      'events',
      params: params,
      text: !json,
    );
    return _print(reply, decorate: decorate);
  }

  Future<int> _dispatch() async {
    if (command.rest.length != 1) {
      throw const FormatException('usage: dispatch <dispatchId>');
    }
    final raw = command.rest.single.replaceFirst('#', '');
    final id = int.tryParse(raw);
    if (id == null) {
      throw FormatException('dispatchId must be an integer, got "$raw"');
    }
    if (fromFile) {
      final chain = chainOf(fileModel, id);
      if (chain == null) {
        err.writeln('unknown dispatch #$id');
        return QueryExit.noSession;
      }
      _emit(chain.toJson(), renderChain(fileModel, chain));
      return QueryExit.ok;
    }
    return _serverQuery('dispatches/$id');
  }

  Future<int> _state() async {
    if (command.rest.length != 1) {
      throw const FormatException(
        'usage: state <vm> [--at-seq N | --at T] [--diff]',
      );
    }
    final vm = VmSelector.parse(command.rest.single);
    final atSeq = _intOption(command, 'at-seq');
    final atT = _timeOption(command, 'at');
    if (atSeq != null && atT != null) {
      throw const FormatException('--at-seq and --at are exclusive');
    }
    final diff = command.flag('diff');
    if (fromFile) {
      final state = stateOf(
        fileModel,
        vm,
        atSeq: atSeq,
        atT: atT,
        withDiff: diff,
      );
      if (state == null) {
        err.writeln(
          'unknown ViewModel $vm (known: ${fileModel.tracks.keys.join(', ')})',
        );
        return QueryExit.noSession;
      }
      _emit(state.toJson(), renderState(state));
      return QueryExit.ok;
    }
    return _serverQuery(
      'state',
      params: {
        'vm': '$vm',
        if (atSeq != null) 'seq': '$atSeq',
        if (atT != null) 't': '$atT',
        if (diff) 'diff': '1',
      },
    );
  }

  Future<int> _errors() async {
    final afterSeq = _intOption(command, 'after-seq') ?? 0;
    if (fromFile) {
      final errors = errorsOf(fileModel, afterSeq: afterSeq);
      _emit({
        'errors': [for (final e in errors) e.toJson()],
        'nextAfterSeq': fileModel.lastSeq,
      }, renderErrors(fileModel, errors));
      return QueryExit.ok;
    }
    return _serverQuery(
      'errors',
      params: {if (afterSeq > 0) 'afterSeq': '$afterSeq'},
    );
  }

  /// The static map: `--map`, else `./chassis_map.json`, else the
  /// server's (when reachable). Null when none.
  Future<StaticMap?> _staticMap() async {
    final path = args.option('map');
    final file = File(path ?? 'chassis_map.json');
    if (file.existsSync()) {
      try {
        return StaticMap.fromJson(
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>(),
        );
      } on FormatException catch (e) {
        throw QueryFailure(
          QueryExit.badFile,
          'cannot read ${file.path}: ${e.message}',
        );
      }
    }
    if (path != null) {
      throw QueryFailure(QueryExit.badFile, 'map file not found: $path');
    }
    if (fromFile) return null;
    try {
      final body = await client.map();
      if (body == null) return null;
      return StaticMap.fromJson(
        (jsonDecode(body) as Map).cast<String, Object?>(),
      );
    } on QueryFailure {
      return null; // No server: the map is optional here.
    }
  }

  /// The session model for the map: the file's, or the server session's
  /// (fetched whole), or null when neither is available.
  Future<SessionModel?> _modelForMap() async {
    if (fromFile) return fileModel;
    try {
      final session = await _session();
      return SessionModel.build(
        TraceCodec.decode(await client.trace(session.id)),
      );
    } on QueryFailure {
      return null; // No server or no session: the static map alone.
    }
  }

  /// The merged graph, and the session model it was merged with (null
  /// when the static map stands alone).
  Future<(Graph, SessionModel?)> _graph() async {
    final model = await _modelForMap();
    final staticMap = args.option('map') != null
        ? await _staticMap()
        : sessionStaticMap(model) ?? await _staticMap();
    if (staticMap == null && model == null) {
      throw const QueryFailure(
        QueryExit.badFile,
        'no map and no session: run from the app directory (chassis_map.json), '
        'pass --map, or start the viewer with the app connected',
      );
    }
    return (buildGraph(model, staticMap), model);
  }

  Future<int> _map() async {
    final (graph, _) = await _graph();
    final kind = command.option('kind');
    final kinds = switch (kind) {
      null => null,
      'vm' || 'viewModel' => {NodeKind.viewModel},
      'message' ||
      'msg' => {NodeKind.command, NodeKind.readQuery, NodeKind.watchQuery},
      'command' => {NodeKind.command},
      'read' || 'readQuery' => {NodeKind.readQuery},
      'watch' || 'watchQuery' => {NodeKind.watchQuery},
      'handler' => {NodeKind.handler},
      'port' => {NodeKind.port},
      'impl' || 'implementation' => {NodeKind.implementation},
      _ => throw FormatException(
        '--kind must be vm, message, handler, port, or impl, got "$kind"',
      ),
    };
    final grep = command.option('grep');
    if (json) {
      final nodes = graph.nodes.values.where((n) {
        if (kinds != null && !kinds.contains(n.kind)) return false;
        if (grep != null &&
            !n.name.toLowerCase().contains(grep.toLowerCase())) {
          return false;
        }
        return true;
      });
      out.writeln(
        jsonEncode({
          'nodes': [for (final n in nodes) n.toJson()],
          'edges': [for (final e in graph.edges.values) e.toJson()],
          'hasStaticMap': graph.hasStaticMap,
        }),
      );
      return QueryExit.ok;
    }
    if (!graph.hasStaticMap) {
      out.writeln(
        '(observed only — no static map: include chassisMap in TelemetryRecorder, '
        'or pass --map)',
      );
    }
    out.writeln(renderGraph(graph, kinds: kinds, grep: grep));
    return QueryExit.ok;
  }

  Future<int> _describe() async {
    if (command.rest.length != 1) {
      throw const FormatException('usage: describe <name|id>');
    }
    final name = command.rest.single;
    final (graph, model) = await _graph();
    final node = graph.find(name);
    if (node == null) {
      final candidates = graph.named(name);
      if (candidates.length > 1) {
        err.writeln(
          '"$name" is ambiguous; use an id: ${candidates.map((n) => n.id).join(', ')}',
        );
      } else {
        final close = graph.nodes.values
            .where((n) => n.name.toLowerCase().contains(name.toLowerCase()))
            .map((n) => n.name)
            .take(8)
            .join(', ');
        err.writeln(
          'unknown node "$name"${close.isEmpty ? '' : ' (did you mean: $close)'}',
        );
      }
      return QueryExit.noSession;
    }
    final registry = model?.handlers[node.name];
    if (json) {
      out.writeln(
        jsonEncode({
          ...node.toJson(),
          if (registry != null)
            'registry': {'handler': registry.handler, 'kind': registry.kind},
          'stats': graph.stats[node.id]?.toJson(),
          'edges': [for (final e in graph.edgesOf(node.id)) e.toJson()],
        }),
      );
    } else {
      out.writeln(renderNode(graph, node, registry: registry));
    }
    return QueryExit.ok;
  }

  Future<int> _export() async {
    final afterSeq = _intOption(command, 'after-seq') ?? 0;
    final fromT = _timeOption(command, 'from');
    final toT = _timeOption(command, 'to');
    final Trace trace;
    final String id;
    if (fromFile) {
      trace = fileTrace;
      id = trace.header.id;
    } else {
      final session = await _session();
      trace = TraceCodec.decode(await client.trace(session.id));
      id = session.id;
    }
    final events = [
      for (final e in trace.events)
        if (e.seq > afterSeq &&
            (fromT == null || e.t >= fromT) &&
            (toT == null || e.t <= toT))
          e,
    ];
    final path = command.option('out') ?? '${_fileStem(id)}.chassis-trace.json';
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      '${TraceCodec.encodeJson(Trace(header: trace.header, events: events), pretty: true)}\n',
    );
    _emit({
      'path': file.path,
      'events': events.length,
      'sessionId': id,
    }, 'wrote ${file.path} (${events.length} events)');
    return QueryExit.ok;
  }

  Future<int> _mark() async {
    _requireServer('mark');
    if (command.rest.isEmpty) {
      throw const FormatException('usage: mark <label>');
    }
    final label = command.rest.join(' ');
    final session = await _session();
    final reply = await client.mark(session.id, label, text: !json);
    return _print(reply);
  }
}

String _isoSeconds(DateTime t) => t.toUtc().toIso8601String().split('.').first;

String _fileStem(String id) {
  var stem = id.startsWith('file:') ? id.substring(5) : id;
  for (final ext in const ['.chassis-trace.ndjson', '.chassis-trace.json']) {
    if (stem.endsWith(ext)) stem = stem.substring(0, stem.length - ext.length);
  }
  return stem.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
}
