// The static map and the merged graph — parity with the viewer's
// `model/session.test.ts` › graph.
import 'dart:io';

import 'package:chassis_telemetry/trace.dart';
import 'package:flutter_test/flutter_test.dart';

final Map<String, Object?> sampleMap = {
  'format': 'chassis-map',
  'version': 1,
  'package': 'evolveme',
  'nodes': [
    {
      'id': 'vm:JournalViewModel',
      'kind': 'viewModel',
      'name': 'JournalViewModel',
      'feature': 'journal',
      'stateType': 'JournalState',
      'source': {
        'file': 'lib/features/journal/journal_view_model.dart',
        'line': 12,
      },
    },
    {
      'id': 'msg:LogMealCommand',
      'kind': 'command',
      'name': 'LogMealCommand',
      'feature': 'journal',
      'resultType': 'Meal',
    },
    {
      'id': 'msg:ArchiveDayCommand',
      'kind': 'command',
      'name': 'ArchiveDayCommand',
      'feature': 'journal',
    },
    {
      'id': 'handler:LogMealHandler',
      'kind': 'handler',
      'name': 'LogMealHandler',
    },
    {
      'id': 'port:IJournalRepository',
      'kind': 'port',
      'name': 'IJournalRepository',
    },
    {'id': 'x:Future', 'kind': 'hologram', 'name': 'Future'},
  ],
  'edges': [
    {
      'from': 'vm:JournalViewModel',
      'to': 'msg:LogMealCommand',
      'kind': 'dispatches',
    },
    {
      'from': 'vm:JournalViewModel',
      'to': 'msg:ArchiveDayCommand',
      'kind': 'dispatches',
    },
    {
      'from': 'handler:LogMealHandler',
      'to': 'port:IJournalRepository',
      'kind': 'dependsOn',
    },
    {'from': 'handler:LogMealHandler', 'to': 'x:Future', 'kind': 'teleports'},
  ],
};

void main() {
  final trace = TraceCodec.decode(
    File('test/fixtures/sample.chassis-trace.json').readAsStringSync(),
  );
  final model = SessionModel.build(trace);

  group('StaticMap', () {
    test('parses nodes and edges, skipping unknown kinds', () {
      final map = StaticMap.fromJson(sampleMap);
      expect(map.package, 'evolveme');
      expect(map.nodes, hasLength(5));
      expect(map.edges, hasLength(3));
      final vm = map.nodes.first;
      expect(vm.kind, NodeKind.viewModel);
      expect(vm.stateType, 'JournalState');
      expect('${vm.source}', 'lib/features/journal/journal_view_model.dart:12');
    });

    test('rejects other formats and newer versions', () {
      expect(
        () => StaticMap.fromJson({'format': 'chassis-trace', 'version': 1}),
        throwsFormatException,
      );
      expect(
        () => StaticMap.fromJson({'format': 'chassis-map', 'version': 2}),
        throwsFormatException,
      );
    });
  });

  group('buildGraph', () {
    test('derives ViewModels, messages, and handlers from the session', () {
      final graph = buildGraph(model, null);
      expect(
        graph.nodes[vmNodeId('JournalViewModel')]?.kind,
        NodeKind.viewModel,
      );
      expect(graph.nodes[msgNodeId('LogMealCommand')]?.kind, NodeKind.command);
      expect(
        graph.nodes[msgNodeId('GetDailySummaryQuery')]?.kind,
        NodeKind.readQuery,
      );
      expect(
        graph.nodes[msgNodeId('WatchDailyJournalQuery')]?.kind,
        NodeKind.watchQuery,
      );
      expect(
        graph.nodes[handlerNodeId('LogMealHandler')]?.kind,
        NodeKind.handler,
      );
      final dispatch =
          graph.edges[edgeId(
            vmNodeId('JournalViewModel'),
            msgNodeId('LogMealCommand'),
          )];
      expect(dispatch?.provenance, Provenance.confirmed);
      expect(dispatch?.kind, EdgeKind.dispatches);
      final handled =
          graph.edges[edgeId(
            msgNodeId('LogMealCommand'),
            handlerNodeId('LogMealHandler'),
          )];
      expect(handled?.provenance, Provenance.confirmed);
      expect(graph.stats[msgNodeId('LogMealCommand')]?.dispatches, 2);
      expect(graph.stats[handlerNodeId('DeleteMealHandler')]?.errors, 1);
      expect(graph.stats[msgNodeId('WatchDailyJournalQuery')]?.watches, 1);
      expect(graph.hasStaticMap, isFalse);
      expect(graph.features, isEmpty);
    });

    test('merges a static map with provenance', () {
      final graph = buildGraph(model, StaticMap.fromJson(sampleMap));
      expect(
        graph.edges['vm:JournalViewModel→msg:LogMealCommand']?.provenance,
        Provenance.confirmed,
      );
      expect(
        graph.edges['vm:JournalViewModel→msg:ArchiveDayCommand']?.provenance,
        Provenance.inferred,
      );
      expect(
        graph.edges['vm:JournalViewModel→msg:DeleteMealCommand']?.provenance,
        Provenance.runtimeOnly,
      );
      expect(
        graph
            .edges['handler:LogMealHandler→port:IJournalRepository']
            ?.provenance,
        Provenance.inferred,
      );
      expect(graph.features, ['journal']);
      expect(graph.nodes['msg:ArchiveDayCommand']?.isRuntime, isFalse);
      expect(graph.nodes['msg:ArchiveDayCommand']?.isStatic, isTrue);
      expect(graph.nodes['msg:DeleteMealCommand']?.isStatic, isFalse);
      expect(graph.nodes['vm:JournalViewModel']?.stateType, 'JournalState');
      expect(graph.hasStaticMap, isTrue);
    });

    test('a map alone', () {
      final graph = buildGraph(null, StaticMap.fromJson(sampleMap));
      expect(graph.nodes, hasLength(5));
      expect(
        graph.edges.values.every((e) => e.provenance == Provenance.inferred),
        isTrue,
      );
      expect(graph.stats, isEmpty);
    });

    test('find, named, edgesOf', () {
      final graph = buildGraph(model, StaticMap.fromJson(sampleMap));
      expect(graph.find('LogMealCommand')?.id, 'msg:LogMealCommand');
      expect(graph.find('msg:LogMealCommand')?.name, 'LogMealCommand');
      expect(graph.find('Nope'), isNull);
      expect(graph.named('LogMealHandler'), hasLength(1));
      final edges = graph.edgesOf('msg:LogMealCommand');
      expect(edges.map((e) => e.kind), [
        EdgeKind.dispatches,
        EdgeKind.handledBy,
      ]);
    });

    test('serializes with wire names', () {
      final json = buildGraph(model, StaticMap.fromJson(sampleMap)).toJson();
      final edges = (json['edges'] as List).cast<Map<String, Object?>>();
      expect(
        edges.firstWhere(
          (e) => e['to'] == 'msg:DeleteMealCommand',
        )['provenance'],
        'runtime-only',
      );
      expect(json['hasStaticMap'], isTrue);
    });
  });

  group('render', () {
    final graph = buildGraph(model, StaticMap.fromJson(sampleMap));

    test('renderGraph groups by layer and filters', () {
      final text = renderGraph(graph, kinds: {NodeKind.command});
      expect(text.split('\n').first, 'Messages');
      expect(
        text,
        contains(
          '  ArchiveDayCommand             command · feature journal · not observed',
        ),
      );
      expect(
        text,
        contains(
          '  DeleteMealCommand             command · runtime-only · 2 dispatches · 1 error',
        ),
      );
      expect(renderGraph(graph, grep: 'weight').split('\n'), hasLength(10));
      expect(renderGraph(graph, grep: 'zzz'), '(no nodes)');
    });

    test('renderNode', () {
      expect(
        renderNode(
          graph,
          graph.find('LogMealCommand')!,
          registry: model.handlers['LogMealCommand'],
        ),
        '''
LogMealCommand · command · feature journal
result Meal
registry → LogMealHandler (command)
presence static · observed
runtime 2 dispatches · median 44 ms
edges
  ← JournalViewModel · dispatches · confirmed
  → LogMealHandler · handledBy · runtime-only''',
      );
      expect(renderNode(graph, graph.find('JournalViewModel')!), '''
JournalViewModel · viewModel · feature journal
source lib/features/journal/journal_view_model.dart:12
state JournalState
presence static · observed
runtime 6 dispatches · 1 watch · 2 errors · median 33 ms
edges
  → LogMealCommand · dispatches · confirmed
  → ArchiveDayCommand · dispatches · inferred
  → WatchDailyJournalQuery · dispatches · runtime-only
  → GetDailySummaryQuery · dispatches · runtime-only
  → DeleteMealCommand · dispatches · runtime-only''');
    });
  });
}
