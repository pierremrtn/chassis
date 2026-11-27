import 'package:chassis_trace/src/query/session_model.dart';

// The architectural graph: nodes (ViewModels, messages, handlers, ports,
// implementations) and typed edges, each with a provenance — `inferred`
// (static map only), `confirmed` (static and observed at runtime),
// `runtime-only` (observed, absent from the static map: a blind spot of the
// static analysis). Two sources feed it: an optional static map
// (`chassis_map.json` from chassis_builder — MAP_FORMAT.md there) and the
// session (dispatches, the header's handler registry).
//
// Port of the viewer's `model/graph.ts`, without the layout.

/// Name of the static map format.
const String mapFormatName = 'chassis-map';

/// Highest static map version this reader understands.
const int mapFormatVersion = 1;

/// The kinds of node on the map.
enum NodeKind {
  viewModel,
  command,
  readQuery,
  watchQuery,
  handler,
  port,
  implementation;

  /// Parses a wire name; null for an unknown kind (a newer producer).
  static NodeKind? parse(Object? name) {
    for (final kind in values) {
      if (kind.name == name) return kind;
    }
    return null;
  }

  /// Whether the node is a message (command, read, or watch query).
  bool get isMessage =>
      this == NodeKind.command ||
      this == NodeKind.readQuery ||
      this == NodeKind.watchQuery;

  /// The column of the kind on the map, left to right.
  int get layer => switch (this) {
    NodeKind.viewModel => 0,
    NodeKind.command || NodeKind.readQuery || NodeKind.watchQuery => 1,
    NodeKind.handler => 2,
    NodeKind.port => 3,
    NodeKind.implementation => 4,
  };
}

/// The kinds of edge on the map.
enum EdgeKind {
  dispatches,
  handledBy,
  dependsOn,
  implementedBy;

  static EdgeKind? parse(Object? name) {
    for (final kind in values) {
      if (kind.name == name) return kind;
    }
    return null;
  }
}

/// Where an edge comes from.
enum Provenance {
  /// In the static map, never observed.
  inferred,

  /// In the static map and observed in the session (or observed with no
  /// static map to contradict it).
  confirmed,

  /// Observed in the session, absent from the static map.
  runtimeOnly;

  /// The wire name (`runtime-only`).
  String get wireName => this == Provenance.runtimeOnly ? 'runtime-only' : name;
}

/// The source location of a declaration.
class const SourceRef({required final String file, final int? line}) {
  factory SourceRef.fromJson(Map<String, Object?> json) => SourceRef(
    file: json['file'] as String,
    line: (json['line'] as num?)?.toInt(),
  );

  Map<String, Object?> toJson() => {
    'file': file,
    if (line != null) 'line': line,
  };

  @override
  String toString() => line == null ? file : '$file:$line';
}

/// A node of the static map.
class const StaticMapNode({
  required final String id,
  required final NodeKind kind,
  required final String name,
  final String? feature,
  final String? stateType,
  final String? eventType,
  final String? resultType,
  final SourceRef? source,
});

/// An edge of the static map.
class const StaticMapEdge({
  required final String from,
  required final String to,
  required final EdgeKind kind,
});

/// The static map of an app (`chassis_map.json`).
class const StaticMap({
  final String? package,
  final String? generatedAt,
  required final List<StaticMapNode> nodes,
  required final List<StaticMapEdge> edges,
}) {
  /// Parses a decoded `chassis_map.json`. Nodes and edges of unknown kinds
  /// are skipped (readers ignore what they do not know); an unknown format
  /// or a newer version throws a [FormatException].
  factory StaticMap.fromJson(Map<String, Object?> json) {
    if (json['format'] != mapFormatName) {
      throw FormatException('Not a $mapFormatName (format: ${json['format']})');
    }
    final version = json['version'];
    if (version is! int || version > mapFormatVersion) {
      throw FormatException(
        'Unsupported $mapFormatName version $version '
        '(this reader supports up to $mapFormatVersion)',
      );
    }
    final nodes = <StaticMapNode>[];
    for (final raw in (json['nodes'] as List?) ?? const []) {
      final node = (raw as Map).cast<String, Object?>();
      final kind = NodeKind.parse(node['kind']);
      if (kind == null) continue;
      final source = node['source'];
      nodes.add(
        StaticMapNode(
          id: node['id'] as String,
          kind: kind,
          name: node['name'] as String,
          feature: node['feature'] as String?,
          stateType: node['stateType'] as String?,
          eventType: node['eventType'] as String?,
          resultType: node['resultType'] as String?,
          source: source is Map
              ? SourceRef.fromJson(source.cast<String, Object?>())
              : null,
        ),
      );
    }
    final edges = <StaticMapEdge>[];
    for (final raw in (json['edges'] as List?) ?? const []) {
      final edge = (raw as Map).cast<String, Object?>();
      final kind = EdgeKind.parse(edge['kind']);
      if (kind == null) continue;
      edges.add(
        StaticMapEdge(
          from: edge['from'] as String,
          to: edge['to'] as String,
          kind: kind,
        ),
      );
    }
    return StaticMap(
      package: json['package'] as String?,
      generatedAt: json['generatedAt'] as String?,
      nodes: nodes,
      edges: edges,
    );
  }
}

// ── Ids ──────────────────────────────────────────────────────────────────

/// `vm:<Type>` — the id of a ViewModel node.
String vmNodeId(String type) => 'vm:$type';

/// `msg:<Type>` — the id of a message node.
String msgNodeId(String type) => 'msg:$type';

/// `handler:<Type>` — the id of a handler node.
String handlerNodeId(String type) => 'handler:$type';

/// `from→to` — the id of an edge.
String edgeId(String from, String to) => '$from→$to';

NodeKind _kindOfMessage(String kind) => switch (kind) {
  'read' => NodeKind.readQuery,
  'watch' => NodeKind.watchQuery,
  _ => NodeKind.command,
};

NodeKind _kindOfFlow(FlowKind kind) => switch (kind) {
  FlowKind.command => NodeKind.command,
  FlowKind.read => NodeKind.readQuery,
  FlowKind.watch => NodeKind.watchQuery,
};

// ── Graph ────────────────────────────────────────────────────────────────

/// A node of the merged graph.
class GraphNode({
  required final String id,
  required final NodeKind kind,
  required final String name,
}) {
  String? feature;
  String? stateType;
  String? eventType;
  String? resultType;
  SourceRef? source;

  /// Present in the static map.
  bool isStatic = false;

  /// Observed in the session (or registered in its handler registry).
  bool isRuntime = false;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'name': name,
    if (feature != null) 'feature': feature,
    if (stateType != null) 'stateType': stateType,
    if (eventType != null) 'eventType': eventType,
    if (resultType != null) 'resultType': resultType,
    if (source != null) 'source': source!.toJson(),
    'static': isStatic,
    'runtime': isRuntime,
  };
}

/// An edge of the merged graph.
class GraphEdge({
  required final String id,
  required final String from,
  required final String to,
  required final EdgeKind kind,
}) {
  Provenance provenance = Provenance.inferred;

  Map<String, Object?> toJson() => {
    'from': from,
    'to': to,
    'kind': kind.name,
    'provenance': provenance.wireName,
  };
}

/// Runtime counters of a node.
class NodeStats {
  int dispatches = 0;
  int errors = 0;
  int inflight = 0;
  int watches = 0;
  final List<int> durations = [];

  double? get medianDurationUs => median(durations);

  Map<String, Object?> toJson() => {
    'dispatches': dispatches,
    'errors': errors,
    'inflight': inflight,
    'watches': watches,
    'medianDurationUs': medianDurationUs,
  };
}

/// The merged graph of a static map and/or a session.
class const Graph({
  required final Map<String, GraphNode> nodes,
  required final Map<String, GraphEdge> edges,
  required final Map<String, NodeStats> stats,
  required final List<String> features,
  required final bool hasStaticMap,
}) {
  /// Edges touching [id], in insertion order.
  List<GraphEdge> edgesOf(String id) => [
    for (final e in edges.values)
      if (e.from == id || e.to == id) e,
  ];

  /// The node with this id, or — failing that — the unique node with this
  /// name (any kind). Null when neither matches; ambiguous names return
  /// null too (use the id).
  GraphNode? find(String idOrName) {
    final byId = nodes[idOrName];
    if (byId != null) return byId;
    final byName = [
      for (final n in nodes.values)
        if (n.name == idOrName) n,
    ];
    return byName.length == 1 ? byName.single : null;
  }

  /// Nodes named [name], any kind.
  List<GraphNode> named(String name) => [
    for (final n in nodes.values)
      if (n.name == name) n,
  ];

  Map<String, Object?> toJson() => {
    'nodes': [for (final n in nodes.values) n.toJson()],
    'edges': [for (final e in edges.values) e.toJson()],
    'stats': {for (final e in stats.entries) e.key: e.value.toJson()},
    'features': features,
    'hasStaticMap': hasStaticMap,
  };
}

/// Merges [staticMap] and [model] (either may be null) into a [Graph].
///
/// Runtime edges are `confirmed` when the static map agrees, `runtime-only`
/// when it exists but lacks them, and — with no static map at all —
/// `confirmed` (observed is real; there is nothing to contradict).
Graph buildGraph(SessionModel? model, StaticMap? staticMap) {
  staticMap ??= sessionStaticMap(model);
  final nodes = <String, GraphNode>{};
  final edges = <String, GraphEdge>{};
  final stats = <String, NodeStats>{};

  GraphNode node(String id, NodeKind kind, String name) =>
      nodes.putIfAbsent(id, () => GraphNode(id: id, kind: kind, name: name));
  GraphEdge edge(String from, String to, EdgeKind kind) {
    final id = edgeId(from, to);
    return edges.putIfAbsent(
      id,
      () => GraphEdge(id: id, from: from, to: to, kind: kind),
    );
  }

  NodeStats statsOf(String id) => stats.putIfAbsent(id, NodeStats.new);

  // 1. Static map.
  if (staticMap != null) {
    for (final sn in staticMap.nodes) {
      node(sn.id, sn.kind, sn.name)
        ..isStatic = true
        ..feature = sn.feature
        ..stateType = sn.stateType
        ..eventType = sn.eventType
        ..resultType = sn.resultType
        ..source = sn.source;
    }
    for (final se in staticMap.edges) {
      if (!nodes.containsKey(se.from) || !nodes.containsKey(se.to)) continue;
      edge(se.from, se.to, se.kind).provenance = Provenance.inferred;
    }
  }
  final staticEdgeIds = {
    for (final e in staticMap?.edges ?? const <StaticMapEdge>[])
      edgeId(e.from, e.to),
  };
  void observe(String from, String to, EdgeKind kind) {
    final e = edge(from, to, kind);
    e.provenance = staticMap == null || staticEdgeIds.contains(e.id)
        ? Provenance.confirmed
        : Provenance.runtimeOnly;
  }

  if (model != null) {
    // 2. Handler registry: messages + handlers known to the mediator.
    for (final entry in model.handlers.entries) {
      final message = entry.key;
      node(
        msgNodeId(message),
        _kindOfMessage(entry.value.kind),
        message,
      ).isRuntime = true;
      node(
        handlerNodeId(entry.value.handler),
        NodeKind.handler,
        entry.value.handler,
      ).isRuntime = true;
      // Registered but maybe never dispatched: structural truth, shown as
      // inferred until a dispatch confirms it.
      edge(
        msgNodeId(message),
        handlerNodeId(entry.value.handler),
        EdgeKind.handledBy,
      );
    }
    // 3. Observed flows.
    for (final flow in model.flows.values) {
      final vmId = vmNodeId(flow.vm.type);
      node(vmId, NodeKind.viewModel, flow.vm.type).isRuntime = true;
      final mId = msgNodeId(flow.messageType);
      node(mId, _kindOfFlow(flow.kind), flow.messageType).isRuntime = true;
      observe(vmId, mId, EdgeKind.dispatches);
      final handler = flow.handler;
      if (handler != null) {
        final hId = handlerNodeId(handler);
        node(hId, NodeKind.handler, handler).isRuntime = true;
        if (flow.sentAt != null || flow.kind == FlowKind.watch) {
          observe(mId, hId, EdgeKind.handledBy);
        }
      }
      for (final id in [
        vmId,
        mId,
        if (handler != null) handlerNodeId(handler),
      ]) {
        final s = statsOf(id);
        if (flow.kind == FlowKind.watch) {
          s.watches++;
        } else {
          s.dispatches++;
          if (flow.status == FlowStatus.inflight) s.inflight++;
          if (flow.durationUs != null) s.durations.add(flow.durationUs!);
        }
        if (flow.error) s.errors++;
      }
    }
    // ViewModels that never dispatched still exist.
    for (final track in model.tracks.values) {
      node(
        vmNodeId(track.vm.type),
        NodeKind.viewModel,
        track.vm.type,
      ).isRuntime = true;
    }
  }

  final features = {
    for (final n in nodes.values)
      if (n.feature != null) n.feature!,
  }.toList()..sort();
  return Graph(
    nodes: nodes,
    edges: edges,
    stats: stats,
    features: features,
    hasStaticMap: staticMap != null,
  );
}

/// The map carried by this session's initialization header. Unknown map
/// versions are ignored so the runtime trace remains readable.
StaticMap? sessionStaticMap(SessionModel? model) {
  final json = model?.header.staticMap;
  if (json == null) return null;
  try {
    return StaticMap.fromJson(json);
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
}
