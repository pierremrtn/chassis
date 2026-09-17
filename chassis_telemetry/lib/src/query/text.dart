import 'package:chassis_telemetry/src/query/describe.dart';
import 'package:chassis_telemetry/src/query/diff.dart';
import 'package:chassis_telemetry/src/query/projections.dart';
import 'package:chassis_telemetry/src/query/session_model.dart';
import 'package:chassis_telemetry/src/query/static_map.dart';
import 'package:chassis_telemetry/src/query/value.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';

// Compact text renderings of the projections — one line per event, short
// lines, no raw JSON — for a terminal and for an agent's context budget.
// Every event line starts with its `seq`, so a reader can cursor from it.

// ── Time ─────────────────────────────────────────────────────────────────

String _pad(int n, [int width = 2]) => n.toString().padLeft(width, '0');

/// `00:00:04.430` — hours:minutes:seconds.millis since the session start.
String formatClock(int us) {
  final totalMs = us < 0 ? 0 : us ~/ 1000;
  final ms = totalMs % 1000;
  final totalS = totalMs ~/ 1000;
  final s = totalS % 60;
  final m = (totalS ~/ 60) % 60;
  final h = totalS ~/ 3600;
  return '${_pad(h)}:${_pad(m)}:${_pad(s)}.${_pad(ms, 3)}';
}

/// `00:04.430` — without hours while the session is under an hour.
String formatClockShort(int us) {
  final full = formatClock(us);
  return us < 3600000000 ? full.substring(3) : full;
}

/// A duration: `42 µs`, `230 ms`, `1.4 s`, `3 min`.
String formatDuration(num us) {
  if (us < 1000) return '${us.round()} µs';
  if (us < 10000) return '${(us / 1000).toStringAsFixed(1)} ms';
  if (us < 1000000) return '${(us / 1000).round()} ms';
  if (us < 60000000) {
    return '${(us / 1000000).toStringAsFixed(us < 10000000 ? 1 : 0)} s';
  }
  return '${(us / 60000000).round()} min';
}

// ── Values ───────────────────────────────────────────────────────────────

/// Renders a value as an indented tree, bounded by [maxDepth] and
/// [maxItems] per collection (the encoder's caps already apply upstream).
String renderValue(
  Object? value, {
  int indent = 0,
  int maxDepth = 4,
  int maxItems = 20,
}) {
  final out = StringBuffer();
  _renderValue(out, null, value, indent, maxDepth, maxItems);
  return out.toString().trimRight();
}

void _renderValue(
  StringBuffer out,
  String? key,
  Object? value,
  int indent,
  int depthLeft,
  int maxItems,
) {
  final prefix = '${'  ' * indent}${key == null ? '' : '$key: '}';
  final object = asObject(value);
  final List<MapEntry<String, Object?>> children;
  final String head;
  if (value is List) {
    final n = countOf(value) ?? value.length;
    head = 'List ($n)';
    children = [
      for (var i = 0; i < value.length; i++)
        if (asObject(value[i])?[r'$truncated'] != 'items')
          MapEntry('$i', value[i]),
    ];
  } else if (object != null &&
      !object.containsKey(r'$repr') &&
      object[r'$redacted'] != true &&
      object[r'$truncated'] != 'depth') {
    final type = typeOf(object);
    final entries = object[r'$entries'];
    if (entries is List) {
      head = 'Map (${entries.length})';
      children = [
        for (var i = 0; i < entries.length; i++) MapEntry('$i', entries[i]),
      ];
    } else if (object.containsKey(r'$value')) {
      head = type;
      children = [MapEntry(r'$value', object[r'$value'])];
    } else {
      final async = asyncKindOf(object);
      head = async == null ? type : summarize(object);
      children = fieldsOf(object);
    }
  } else {
    out.writeln('$prefix${summarize(value)}');
    return;
  }
  if (children.isEmpty) {
    out.writeln('$prefix$head');
    return;
  }
  if (depthLeft <= 0) {
    out.writeln('$prefix$head …');
    return;
  }
  out.writeln('$prefix$head');
  var shown = 0;
  for (final child in children) {
    if (shown++ >= maxItems) {
      out.writeln('${'  ' * (indent + 1)}… ${children.length - maxItems} more');
      break;
    }
    _renderValue(
      out,
      child.key,
      child.value,
      indent + 1,
      depthLeft - 1,
      maxItems,
    );
  }
}

/// Renders a diff as one line per change: `~ path: before → after`,
/// `+ path: value`, `- path: value`.
String renderDiff(ValueDiff diff, Object? before, Object? after) {
  if (diff.isEmpty) return '(no change)';
  final lines = <String>[];
  final paths = diff.changes.keys.toList()..sort();
  for (final path in paths) {
    final label = path.isEmpty ? '(root)' : path;
    switch (diff.changes[path]!) {
      case DiffKind.changed:
        lines.add(
          '~ $label: ${summarize(valueAt(before, path))} → '
          '${summarize(valueAt(after, path))}',
        );
      case DiffKind.added:
        lines.add('+ $label: ${summarize(valueAt(after, path))}');
      case DiffKind.removed:
        lines.add('- $label: ${summarize(valueAt(before, path))}');
    }
  }
  return lines.join('\n');
}

// ── Events ───────────────────────────────────────────────────────────────

String _clip(String text, int max) =>
    text.length <= max ? text : '${text.substring(0, max - 1)}…';

/// One event on one line — `seq`, clock, kind, subject · detail, owner,
/// flow:
///
/// ```
/// #12     +00:00.007   dispatchRequested  LogMealCommand · droppable   JournalViewModel#1  flow #3
/// ```
String renderEventLine(SessionModel model, TraceEvent event) {
  final d = describeEvent(model, event);
  final subject = d.detail.isEmpty ? d.subject : '${d.subject} · ${d.detail}';
  final columns = [
    '#${event.seq}'.padRight(6),
    '+${formatClockShort(event.t)}'.padRight(11),
    event.kind.name.padRight(17),
    _clip(subject, 48).padRight(48),
    if (d.ownerKey != null) d.ownerKey!,
    if (d.flowId != null) 'flow #${d.flowId}',
  ];
  return columns.join('  ').trimRight();
}

/// Renders a page of events, one per line, and a trailer when the page
/// was capped: `… more events after seq N` ([moreHint] replaces the
/// default wording; `{seq}` in it is substituted).
String renderEvents(
  SessionModel model,
  EventPage page, {
  String moreHint = '… more events after seq {seq}',
}) {
  if (page.events.isEmpty) return '(no events)';
  final lines = [for (final e in page.events) renderEventLine(model, e)];
  if (page.hasMore) {
    lines.add(moreHint.replaceAll('{seq}', '${page.nextAfterSeq}'));
  }
  return lines.join('\n');
}

// ── Overview ─────────────────────────────────────────────────────────────

String _plural(int n, String one, [String? many]) =>
    '$n ${n == 1 ? one : many ?? '${one}s'}';

/// Renders the session digest.
String renderOverview(SessionOverview o) {
  final h = o.header;
  final who = [h.app, h.environment, h.device].whereType<String>().join(' · ');
  final platform = [
    h.platform,
    if (h.debug == true) 'debug',
  ].whereType<String>().join(', ');
  final lines = <String>[
    'session ${h.id}${who.isEmpty ? '' : ' · $who'}'
        '${platform.isEmpty ? '' : ' ($platform)'}',
    'started ${h.startedAt.toIso8601String()} · '
        'duration ${formatDuration(o.endT)} · ${_plural(o.eventCount, 'event')}'
        ' · last seq ${o.lastSeq}',
    if (h.recorder != null || h.labels.isNotEmpty)
      [
        if (h.recorder != null) 'recorder ${h.recorder}',
        if (h.labels.isNotEmpty)
          'labels ${h.labels.entries.map((e) => '${e.key}=${e.value}').join(' ')}',
      ].join(' · '),
    '',
    'ViewModels (${o.viewModels.length}, ${o.aliveViewModels} alive)',
  ];
  for (final v in o.viewModels) {
    final s = v.stats;
    final parts = [
      v.alive ? 'alive' : 'disposed',
      if (v.createdAt != null) 'created +${formatClockShort(v.createdAt!)}',
      if (v.disposedAt != null) 'disposed +${formatClockShort(v.disposedAt!)}',
      _plural(v.stateChanges, 'state'),
      _plural(s.dispatches, 'dispatch', 'dispatches'),
      if (s.watches > 0) _plural(s.watches, 'watch', 'watches'),
      if (s.errors > 0) _plural(s.errors, 'error'),
      if (s.dropped > 0) '${s.dropped} dropped',
      if (s.debounced > 0) '${s.debounced} debounced',
      if (s.superseded > 0) '${s.superseded} superseded',
    ];
    lines.add('  ${vmKey(v.vm).padRight(24)}  ${parts.join(' · ')}');
  }
  lines
    ..add('')
    ..add('Messages (${o.messages.length})');
  for (final m in o.messages) {
    final median = m.medianDurationUs;
    final parts = [
      m.kind.name,
      if (m.handler != null) '→ ${m.handler}',
      _plural(
        m.flows,
        m.kind == FlowKind.watch ? 'watch' : 'dispatch',
        m.kind == FlowKind.watch ? 'watches' : 'dispatches',
      ),
      if (m.errors > 0) _plural(m.errors, 'error'),
      if (m.inflight > 0) '${m.inflight} in flight',
      if (m.dropped > 0) '${m.dropped} dropped',
      if (m.debounced > 0) '${m.debounced} debounced',
      if (m.queued > 0) '${m.queued} queued',
      if (m.superseded > 0) '${m.superseded} superseded',
      if (median != null)
        '${m.kind == FlowKind.watch ? 'median lifetime' : 'median'} '
            '${formatDuration(median)}',
    ];
    lines.add('  ${m.messageType.padRight(24)}  ${parts.join(' · ')}');
  }
  final outcomes = o.policyOutcomes.entries.map((e) => '${e.key} ${e.value}');
  lines
    ..add('')
    ..add(
      'Policy outcomes: ${outcomes.isEmpty ? 'none' : outcomes.join(' · ')}',
    )
    ..add(
      'Errors: ${o.errorCount}'
      '${o.uncaughtErrorCount > 0 ? ' (${o.uncaughtErrorCount} uncaught)' : ''}'
      ' · Custom events: ${o.customEvents}'
      '${o.openFlows > 0 ? ' · Open flows: ${o.openFlows}' : ''}',
    );
  return lines.join('\n');
}

// ── Chain ────────────────────────────────────────────────────────────────

/// Renders a dispatch chain: the flow's summary, its steps with the time
/// between them, the message params, the result or last emission, and the
/// effects on the ViewModel.
String renderChain(SessionModel model, DispatchChain chain) {
  final flow = chain.flow;
  final header = [
    'flow #${flow.id}',
    flow.kind.name,
    flow.messageType,
    vmKey(flow.vm),
    if (flow.handler != null) '→ ${flow.handler}',
    flow.status.name,
    if (flow.policyType != null && flow.policyType != 'concurrent')
      'policy ${flow.policyType}'
          '${(flow.debounceMs ?? 0) > 0 ? ' ${flow.debounceMs} ms' : ''}',
    if (flow.optimistic == true) 'optimistic',
  ].join(' · ');
  final lines = <String>[header];
  if (flow.params.isNotEmpty) {
    lines.add('params');
    for (final entry in flow.params.entries) {
      lines.add(
        renderValue(
          entry.value,
          indent: 1,
          maxDepth: 2,
        ).replaceFirst(RegExp(r'^\s*'), '  ${entry.key}: '),
      );
    }
  }
  lines.add('chain');
  for (final step in chain.steps) {
    final delta = step.deltaUs == null
        ? ''
        : ' +${formatDuration(step.deltaUs!)}';
    final detail = step.label.detail.isEmpty ? '' : ' · ${step.label.detail}';
    final seq = '  #${step.event.seq}'.padRight(8);
    final when = '+${formatClockShort(step.event.t)}$delta'.padRight(22);
    lines.add('$seq$when${step.label.title}$detail');
  }
  final total =
      'total ${formatDuration(chain.totalUs)}'
      '${flow.durationUs != null && flow.kind != FlowKind.watch ? ' · handler ${formatDuration(flow.durationUs!)}' : ''}'
      '${flow.waitUs != null && flow.waitUs! > 0 ? ' · wait ${formatDuration(flow.waitUs!)}' : ''}'
      '${flow.status.open ? ' · still running' : ''}';
  lines.add('  $total');
  if (flow.result != null) {
    lines
      ..add('result')
      ..add(renderValue(flow.result, indent: 1, maxDepth: 3));
  } else if (flow.emissions.isNotEmpty) {
    final last = flow.emissions.last;
    lines
      ..add('last emission (#${last.seq}, ${flow.emissions.length} total)')
      ..add(renderValue(last.state, indent: 1, maxDepth: 3));
  }
  if (chain.effects.isNotEmpty) {
    lines.add('effects');
    for (final effect in chain.effects) {
      lines.add('  ${renderEventLine(model, effect)}');
    }
  }
  return lines.join('\n');
}

// ── State ────────────────────────────────────────────────────────────────

/// Renders a ViewModel's state: which snapshot, the value as a tree, and
/// the diff with the previous snapshot when computed.
String renderState(VmState state) {
  final snapshot = state.snapshot;
  final lines = <String>[
    '${vmKey(state.track.vm)} · ${state.track.alive ? 'alive' : 'disposed'}',
  ];
  if (snapshot == null) {
    lines.add('(no state recorded)');
    return lines.join('\n');
  }
  lines.add(
    'state #${snapshot.seq} +${formatClockShort(snapshot.t)} · '
    '${snapshot.stateType}'
    '${state.previous == null ? ' (initial)' : ' · previous #${state.previous!.seq}'}',
  );
  lines.add(renderValue(snapshot.value, maxDepth: 4));
  final diff = state.diff;
  if (diff != null) {
    lines
      ..add('diff vs #${state.previous!.seq}')
      ..add(renderDiff(diff, state.previous!.value, snapshot.value));
  }
  return lines.join('\n');
}

// ── Errors ───────────────────────────────────────────────────────────────

/// Renders the errors, one block each: the event line, the description,
/// the chain in short — or, for an uncaught error, where it came from —
/// and the head of the stack trace.
String renderErrors(SessionModel model, List<ErrorEntry> errors) {
  if (errors.isEmpty) return '(no errors)';
  final lines = <String>[];
  for (final entry in errors) {
    lines.add(renderEventLine(model, entry.event));
    lines.add('  ${entry.description}');
    final chain = entry.chain;
    if (chain != null) {
      final steps = chain.steps.map((s) => _shortStep(s.event)).join(' → ');
      lines.add('  $steps · total ${formatDuration(chain.totalUs)}');
    }
    if (entry.source != null) {
      final data = entry.event.data;
      final library = data['library'];
      final coalesced = data['coalesced'];
      lines.add(
        '  ${[entry.source, if (entry.fatal != null) entry.fatal! ? 'fatal' : 'non-fatal', if (library is String) library, if (entry.context != null) entry.context, if (coalesced is num && coalesced > 0) '+$coalesced identical'].join(' · ')}',
      );
    }
    final stack = _stackOf(entry);
    if (stack != null) {
      for (final frame in stack.split('\n').take(3)) {
        lines.add('  ${frame.trim()}');
      }
    }
  }
  return lines.join('\n');
}

/// A chain step in one word: the decision, the result type, the end
/// reason, or the kind.
String _shortStep(TraceEvent event) => switch (event.kind) {
  TraceEventKind.policyOutcome => '${event.data['decision']}',
  TraceEventKind.resultReceived => typeOf(event.data['result']),
  TraceEventKind.watchEmission => typeOf(event.data['state']),
  TraceEventKind.watchEnded => 'ended ${event.data['reason']}',
  _ => event.kind.name,
};

String? _stackOf(ErrorEntry entry) {
  final data = entry.event.data;
  final stack = switch (entry.event.kind) {
    TraceEventKind.uncaughtError => data['stackTrace'],
    TraceEventKind.resultReceived => asObject(data['result'])?['stackTrace'],
    _ => asObject(data['state'])?['stackTrace'],
  };
  return stack is String && stack.isNotEmpty ? stack : null;
}

// ── Map ──────────────────────────────────────────────────────────────────

/// Renders the graph, one node per line, grouped by layer; [kinds] and
/// [grep] (case-insensitive substring of the name) filter the nodes.
String renderGraph(Graph graph, {Set<NodeKind>? kinds, String? grep}) {
  final nodes =
      graph.nodes.values.where((n) {
        if (kinds != null && !kinds.contains(n.kind)) return false;
        if (grep != null &&
            !n.name.toLowerCase().contains(grep.toLowerCase())) {
          return false;
        }
        return true;
      }).toList()..sort((a, b) {
        final byLayer = a.kind.layer.compareTo(b.kind.layer);
        return byLayer != 0 ? byLayer : a.name.compareTo(b.name);
      });
  if (nodes.isEmpty) return '(no nodes)';
  final lines = <String>[];
  int? layer;
  for (final n in nodes) {
    if (n.kind.layer != layer) {
      layer = n.kind.layer;
      if (lines.isNotEmpty) lines.add('');
      lines.add(
        const [
          'ViewModels',
          'Messages',
          'Handlers',
          'Ports',
          'Implementations',
        ][layer],
      );
    }
    lines.add('  ${_nodeLine(graph, n)}');
  }
  return lines.join('\n');
}

String _nodeLine(Graph graph, GraphNode n) {
  final s = graph.stats[n.id];
  final parts = [
    n.kind.name,
    if (n.feature != null) 'feature ${n.feature}',
    if (n.source != null) '${n.source}',
    if (!n.isStatic && n.isRuntime && graph.hasStaticMap) 'runtime-only',
    if (n.isStatic && !n.isRuntime) 'not observed',
    if (s != null && s.dispatches > 0)
      _plural(s.dispatches, 'dispatch', 'dispatches'),
    if (s != null && s.watches > 0) _plural(s.watches, 'watch', 'watches'),
    if (s != null && s.errors > 0) _plural(s.errors, 'error'),
  ];
  return '${n.name.padRight(28)}  ${parts.join(' · ')}';
}

/// Renders one node in full: kind, types, source, edges with provenance,
/// runtime counters, handler registry entry.
String renderNode(Graph graph, GraphNode n, {HandlerEntry? registry}) {
  final lines = <String>[
    '${n.name} · ${n.kind.name}'
        '${n.feature != null ? ' · feature ${n.feature}' : ''}',
    if (n.source != null) 'source ${n.source}',
    if (n.stateType != null) 'state ${n.stateType}',
    if (n.eventType != null) 'events ${n.eventType}',
    if (n.resultType != null) 'result ${n.resultType}',
    if (registry != null) 'registry → ${registry.handler} (${registry.kind})',
    'presence ${n.isStatic ? 'static' : 'not in the static map'} · '
        '${n.isRuntime ? 'observed' : 'not observed'}',
  ];
  final s = graph.stats[n.id];
  if (s != null) {
    final median = s.medianDurationUs;
    lines.add(
      'runtime ${[_plural(s.dispatches, 'dispatch', 'dispatches'), if (s.watches > 0) _plural(s.watches, 'watch', 'watches'), if (s.errors > 0) _plural(s.errors, 'error'), if (s.inflight > 0) '${s.inflight} in flight', if (median != null) 'median ${formatDuration(median)}'].join(' · ')}',
    );
  }
  final edges = graph.edgesOf(n.id);
  if (edges.isNotEmpty) {
    lines.add('edges');
    for (final e in edges) {
      final outgoing = e.from == n.id;
      final other = graph.nodes[outgoing ? e.to : e.from];
      lines.add(
        '  ${outgoing ? '→' : '←'} ${other?.name ?? (outgoing ? e.to : e.from)}'
        ' · ${e.kind.name} · ${e.provenance.wireName}',
      );
    }
  }
  return lines.join('\n');
}
