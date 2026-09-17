// The projections on the sample trace: exact sequences and counts.
import 'dart:io';

import 'package:chassis_telemetry/trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final trace = TraceCodec.decode(
    File('test/fixtures/sample.chassis-trace.json').readAsStringSync(),
  );
  final model = SessionModel.build(trace);

  group('VmSelector', () {
    test('parses Type and Type#id', () {
      expect(VmSelector.parse('TodoViewModel').id, isNull);
      expect(VmSelector.parse('TodoViewModel#2').id, 2);
      expect(VmSelector.parse(' TodoViewModel # 2 ').type, 'TodoViewModel');
      expect(() => VmSelector.parse('Todo#x'), throwsFormatException);
      expect('${VmSelector.parse('A#1')}', 'A#1');
      expect(
        VmSelector.parse('JournalViewModel')
            .matches(const VmRef(type: 'JournalViewModel', id: 4)),
        isTrue,
      );
      expect(
        VmSelector.parse('JournalViewModel#1')
            .matches(const VmRef(type: 'JournalViewModel', id: 4)),
        isFalse,
      );
    });
  });

  group('overviewOf', () {
    final overview = overviewOf(model);

    test('counts the session', () {
      expect(overview.eventCount, 90);
      expect(overview.lastSeq, 90);
      expect(overview.endT, 417999);
      expect(overview.errorCount, 4);
      expect(overview.uncaughtErrorCount, 2);
      expect(overview.customEvents, 2);
      expect(overview.openFlows, 0);
      expect(overview.aliveViewModels, 0);
      expect(overview.viewModels.map((v) => vmKey(v.vm)), [
        'JournalViewModel#1',
        'WeightViewModel#2',
        'FoodSearchViewModel#3',
      ]);
      expect(overview.viewModels[0].stateChanges, 10);
      expect(overview.policyOutcomes, {
        'immediate': 5,
        'dropped': 1,
        'debounced': 5,
        'queued': 2,
      });
    });

    test('digests each message type', () {
      expect(overview.messages.map((m) => m.messageType), [
        'DeleteMealCommand',
        'GetDailySummaryQuery',
        'LogMealCommand',
        'SearchFoodQuery',
        'UpdateWeightCommand',
        'WatchDailyJournalQuery',
        'WatchWeightHistoryQuery',
      ]);
      final search = overview.messages[3];
      expect(search.kind, FlowKind.read);
      expect(search.handler, 'SearchFoodHandler');
      expect(search.flows, 5);
      expect(search.debounced, 5);
      expect(search.superseded, 1);
      expect(search.durations, hasLength(3));
      final logMeal = overview.messages[2];
      expect(logMeal.dropped, 1);
      expect(logMeal.errors, 0);
      expect(logMeal.medianDurationUs, 43532);
      final delete = overview.messages[0];
      expect(delete.errors, 1);
      expect(delete.queued, 1);
      final watch = overview.messages[5];
      expect(watch.kind, FlowKind.watch);
      expect(watch.flows, 1);
    });

    test('serializes', () {
      final json = overview.toJson();
      expect((json['session'] as Map)['id'], 'sample');
      expect((json['viewModels'] as List), hasLength(3));
      expect(
        ((json['messages'] as List).first as Map)['messageType'],
        'DeleteMealCommand',
      );
    });
  });

  group('eventsWhere', () {
    test('no filter returns everything, in order', () {
      final page = eventsWhere(model);
      expect(page.events, hasLength(90));
      expect(page.hasMore, isFalse);
      expect(page.nextAfterSeq, 90);
    });

    test('afterSeq is an exclusive cursor', () {
      final page = eventsWhere(model, afterSeq: 86);
      expect(page.events.map((e) => e.seq), [87, 88, 89, 90]);
      expect(eventsWhere(model, afterSeq: 90).events, isEmpty);
      expect(eventsWhere(model, afterSeq: 90).nextAfterSeq, 90);
    });

    test('kinds', () {
      final page = eventsWhere(model, kinds: {TraceEventKind.resultReceived});
      expect(page.events, hasLength(10));
      expect(
        page.events.every((e) => e.kind == TraceEventKind.resultReceived),
        isTrue,
      );
      final two = eventsWhere(
        model,
        kinds: {TraceEventKind.custom, TraceEventKind.eventSent},
      );
      expect(two.events.map((e) => e.seq), [1, 19, 72, 83]);
    });

    test('vm matches the event or its flow', () {
      final expected = [
        for (final e in trace.events)
          if (e.vm?.type == 'WeightViewModel') e.seq,
      ];
      final page = eventsWhere(model, vm: VmSelector.parse('WeightViewModel'));
      expect(page.events.map((e) => e.seq), expected);
      expect(
        eventsWhere(model, vm: VmSelector.parse('WeightViewModel#2')).events,
        hasLength(expected.length),
      );
      expect(
        eventsWhere(model, vm: VmSelector.parse('WeightViewModel#9')).events,
        isEmpty,
      );
    });

    test('dispatchId', () {
      expect(eventsWhere(model, dispatchId: 3).events.map((e) => e.seq), [
        12,
        13,
        14,
        17,
      ]);
      expect(eventsWhere(model, dispatchId: 99).events, isEmpty);
    });

    test('time window', () {
      final page = eventsWhere(model, fromT: 7613, toT: 7803);
      expect(page.events.map((e) => e.seq), [12, 13, 14, 15, 16]);
      expect(eventsWhere(model, fromT: 416787).events.map((e) => e.seq), [
        88,
        89,
        90,
      ]);
      expect(eventsWhere(model, toT: 117).events, isEmpty);
    });

    test('limit pages with a cursor', () {
      final first = eventsWhere(model, limit: 5);
      expect(first.events.map((e) => e.seq), [1, 2, 3, 4, 5]);
      expect(first.hasMore, isTrue);
      expect(first.nextAfterSeq, 5);
      final second = eventsWhere(model, afterSeq: first.nextAfterSeq, limit: 5);
      expect(second.events.map((e) => e.seq), [6, 7, 8, 9, 10]);
      final last = eventsWhere(model, afterSeq: 87, limit: 5);
      expect(last.events.map((e) => e.seq), [88, 89, 90]);
      expect(last.hasMore, isFalse);
      // An exact fit is not "more".
      expect(eventsWhere(model, afterSeq: 87, limit: 3).hasMore, isFalse);
    });

    test('filters combine', () {
      final page = eventsWhere(
        model,
        kinds: {TraceEventKind.stateChanged},
        vm: VmSelector.parse('FoodSearchViewModel'),
        afterSeq: 40,
        limit: 2,
      );
      expect(page.events.map((e) => e.seq), [41, 46]);
      expect(page.hasMore, isTrue);
    });
  });

  group('chainOf', () {
    test('a command: requested → immediate → sent → result, with effects', () {
      final chain = chainOf(model, 3)!;
      expect(chain.flow.messageType, 'LogMealCommand');
      expect(chain.steps.map((s) => s.event.seq), [12, 13, 14, 17]);
      expect(chain.steps.map((s) => s.label.title), [
        'dispatchRequested #3',
        'policyOutcome immediate',
        'dispatchSent → LogMealHandler',
        'resultReceived AsyncData<Meal>',
      ]);
      expect(chain.steps.map((s) => s.deltaUs), [null, 9, 14, 43532]);
      expect(chain.totalUs, 51168 - 7613);
      expect(chain.effects.map((e) => e.seq), [18, 19]);
      expect(chain.effects.map((e) => e.kind), [
        TraceEventKind.stateChanged,
        TraceEventKind.eventSent,
      ]);
    });

    test('a dropped request has no effects of its own', () {
      final chain = chainOf(model, 4)!;
      expect(chain.steps.map((s) => s.event.seq), [15, 16]);
      expect(
        chain.steps.last.label.detail,
        'run #3 in flight — takes its result',
      );
      expect(chain.effects, isEmpty);
      expect(chain.flow.status, FlowStatus.dropped);
    });

    test('a read with a loading state set before the dispatch', () {
      final chain = chainOf(model, 5)!;
      expect(chain.steps.map((s) => s.event.seq), [22, 23, 25, 26]);
      expect(chain.effects.map((e) => e.seq), [24, 27]);
    });

    test('a debounced read joins the window', () {
      final chain = chainOf(model, 8)!;
      expect(chain.steps.map((s) => s.event.seq), [33, 34, 36, 37]);
      expect(chain.steps[1].label.detail, 'joined the 30 ms window');
      expect(chain.flow.waitUs, 133421 - 100208);
      // Two earlier requests of the same window never dispatched: they
      // stay `requested` until the ViewModel's disposal closes them.
      expect(chainOf(model, 6)!.steps.map((s) => s.event.seq), [29, 30, 86]);
      expect(chainOf(model, 6)!.flow.status, FlowStatus.dropped);
      expect(chainOf(model, 6)!.steps.last.label.title, 'viewModelDisposed');
    });

    test('a superseded result', () {
      final chain = chainOf(model, 9)!;
      expect(chain.flow.invalidation, 'superseded');
      expect(chain.steps.last.label.detail, 'invalidation superseded');
    });

    test('a watch: started → emissions → ended', () {
      final chain = chainOf(model, 1)!;
      expect(chain.steps.map((s) => s.event.seq), [3, 8, 20, 80, 87]);
      expect(chain.steps.last.label.title, 'watchEnded disposed');
      expect(chain.flow.emissions, hasLength(3));
      expect(chain.effects.map((e) => e.seq), [4, 9, 21, 81]);
    });

    test('unknown flow', () {
      expect(chainOf(model, 99), isNull);
    });

    test('serializes', () {
      final json = chainOf(model, 3)!.toJson();
      expect((json['flow'] as Map)['id'], 3);
      expect((json['steps'] as List), hasLength(4));
      expect((json['effects'] as List), hasLength(2));
      expect(json['stillRunning'], isFalse);
    });
  });

  group('stateOf', () {
    test('the latest state by default', () {
      final state = stateOf(model, VmSelector.parse('JournalViewModel'))!;
      expect(state.track.key, 'JournalViewModel#1');
      expect(state.snapshot!.seq, 81);
      expect(state.previous!.seq, 71);
      expect(state.diff, isNull);
    });

    test('at a seq, with the diff against the previous snapshot', () {
      final state = stateOf(
        model,
        VmSelector.parse('JournalViewModel'),
        atSeq: 18,
        withDiff: true,
      )!;
      expect(state.snapshot!.seq, 18);
      expect(state.previous!.seq, 9);
      expect(state.diff!.changes, {'lastLoggedId': DiffKind.changed});
      // A seq between two snapshots resolves to the earlier one.
      expect(
        stateOf(
          model,
          VmSelector.parse('JournalViewModel'),
          atSeq: 19,
        )!.snapshot!.seq,
        18,
      );
    });

    test('at a time', () {
      final state = stateOf(
        model,
        VmSelector.parse('WeightViewModel'),
        atT: 286100,
      )!;
      expect(state.snapshot!.seq, 57);
      expect(
        stateOf(model, VmSelector.parse('WeightViewModel'), atT: 0)!.snapshot,
        isNull,
      );
    });

    test('the initial state has no previous', () {
      final state = stateOf(
        model,
        VmSelector.parse('FoodSearchViewModel'),
        atSeq: 28,
        withDiff: true,
      )!;
      expect(state.snapshot!.seq, 28);
      expect(state.previous, isNull);
      expect(state.diff, isNull);
    });

    test('an explicit instance, and an unknown type', () {
      expect(stateOf(model, VmSelector.parse('WeightViewModel#2')), isNotNull);
      expect(stateOf(model, VmSelector.parse('WeightViewModel#3')), isNull);
      expect(stateOf(model, VmSelector.parse('Nope')), isNull);
    });

    test('resolves the instance alive at the instant', () {
      // Two instances of the same type, the first disposed before the
      // second is created.
      final header = TraceHeader(id: 's', startedAt: DateTime.utc(2026));
      TraceEvent created(int seq, int id) => TraceEvent(
        seq: seq,
        t: seq * 10,
        kind: TraceEventKind.viewModelCreated,
        vm: VmRef(type: 'DetailViewModel', id: id),
        data: {'stateType': 'S', 'state': seq},
      );
      TraceEvent disposed(int seq, int id) => TraceEvent(
        seq: seq,
        t: seq * 10,
        kind: TraceEventKind.viewModelDisposed,
        vm: VmRef(type: 'DetailViewModel', id: id),
      );
      final live = SessionModel(header)
        ..apply([created(1, 1), disposed(2, 1), created(3, 2), disposed(4, 2)]);
      final selector = VmSelector.parse('DetailViewModel');
      expect(resolveTrack(live, selector, atSeq: 1)!.vm.id, 1);
      expect(resolveTrack(live, selector, atSeq: 3)!.vm.id, 2);
      expect(resolveTrack(live, selector)!.vm.id, 2); // latest, all disposed
      expect(stateOf(live, selector, atSeq: 1)!.snapshot!.value, 1);
      expect(stateOf(live, selector, atSeq: 3)!.snapshot!.value, 3);
    });

    test('serializes', () {
      final json = stateOf(
        model,
        VmSelector.parse('JournalViewModel'),
        atSeq: 18,
        withDiff: true,
      )!.toJson();
      expect((json['vm'] as Map)['id'], 1);
      expect((json['state'] as Map)['seq'], 18);
      expect((json['previous'] as Map)['seq'], 9);
      expect((json['diff'] as Map)['changes'], {'lastLoggedId': 'changed'});
    });
  });

  group('errorsOf', () {
    test('lists both failures with their chains', () {
      final errors = errorsOf(model);
      expect(errors.map((e) => e.event.seq), [70, 82, 89, 90]);
      final timeout = errors[0];
      expect(timeout.flow!.messageType, 'GetDailySummaryQuery');
      expect(timeout.flow!.handler, 'GetDailySummaryHandler');
      expect(
        timeout.description,
        'TimeoutFailure · TimeoutException: summary service did not answer',
      );
      expect(timeout.chain!.steps.map((s) => s.event.seq), [66, 67, 69, 70]);
      final delete = errors[1];
      expect(delete.flow!.messageType, 'DeleteMealCommand');
      expect(delete.description, startsWith('StateError · Bad state'));
      expect(delete.source, isNull);
    });

    test('lists the uncaught errors: no flow, no chain, their source', () {
      final [build, sync] = errorsOf(model).sublist(2);
      expect(build.flow, isNull);
      expect(build.chain, isNull);
      expect(build.source, 'framework');
      expect(build.context, 'building JournalScreen(dirty)');
      expect(build.fatal, isTrue);
      // The description keeps the first line of a multi-line message.
      expect(
        build.description,
        'FlutterError · A JournalViewModel was used after being disposed.',
      );
      expect(sync.source, 'isolate');
      expect(sync.context, isNull);
      expect(sync.fatal, isFalse);
      expect(
        sync.description,
        'SyncFailure · SyncException: journal sync failed: '
        '503 Service Unavailable',
      );
      // Described like the viewer's row: the type, then message · context.
      final d = describeEvent(model, build.event);
      expect(d.kindClass, 'k-error');
      expect(d.isError, isTrue);
      expect(d.subject, 'FlutterError');
      expect(
        d.detail,
        'A JournalViewModel was used after being disposed. · '
        'building JournalScreen(dirty)',
      );
      expect(d.owner, '');
      expect(d.flowId, isNull);
      expect(payloadOf(build.event)!.label, 'FlutterError');
      expect((payloadOf(build.event)!.value as Map).keys, [
        r'$type',
        'source',
        'fatal',
        'library',
        'context',
        'error',
        'stackTrace',
      ]);
    });

    test('afterSeq', () {
      expect(errorsOf(model, afterSeq: 70).map((e) => e.event.seq), [
        82,
        89,
        90,
      ]);
      expect(errorsOf(model, afterSeq: 82).map((e) => e.event.seq), [89, 90]);
      expect(errorsOf(model, afterSeq: 90), isEmpty);
    });

    test('serializes', () {
      final json = errorsOf(model).first.toJson();
      expect(json['seq'], 70);
      expect(json['dispatchId'], 13);
      expect(json['messageType'], 'GetDailySummaryQuery');
      expect(json['handler'], 'GetDailySummaryHandler');
      expect((json['error'] as Map)[r'$type'], 'TimeoutFailure');
      expect((json['chain'] as List), hasLength(4));
      final uncaught = errorsOf(model)[2].toJson();
      expect(uncaught['seq'], 89);
      expect(uncaught['kind'], 'uncaughtError');
      expect(uncaught['source'], 'framework');
      expect(uncaught['context'], 'building JournalScreen(dirty)');
      expect(uncaught['fatal'], isTrue);
      expect(uncaught.containsKey('dispatchId'), isFalse);
      expect(uncaught.containsKey('chain'), isFalse);
      expect((uncaught['error'] as Map)[r'$type'], 'FlutterError');
    });
  });
}
