// The session model on the sample trace — the same numbers the viewer's
// `model/session.test.ts` asserts on the same fixture (parity), plus the
// incremental path.
import 'dart:io';

import 'package:chassis_telemetry/trace.dart';
import 'package:flutter_test/flutter_test.dart';

Trace loadFixture() => TraceCodec.decode(
  File('test/fixtures/sample.chassis-trace.json').readAsStringSync(),
);

void main() {
  final trace = loadFixture();
  final model = SessionModel.build(trace);

  test('groups events into flows by dispatchId', () {
    expect(model.events, hasLength(trace.events.length));
    expect(model.flows, hasLength(15));
    final logMeal = model.flows.values
        .where((f) => f.messageType == 'LogMealCommand')
        .toList();
    expect(logMeal, hasLength(2));
    final [first, dropped] = logMeal;
    expect(first.status, FlowStatus.done);
    expect(first.handler, 'LogMealHandler');
    expect(first.durationUs, greaterThan(0));
    expect(first.kind, FlowKind.command);
    expect(first.policyType, 'droppable');
    expect(first.params, {'name': 'Greek yogurt, 200 g', 'kcal': 142});
    expect(dropped.status, FlowStatus.dropped);
    expect(dropped.decision, 'dropped');
    expect(dropped.winnerDispatchId, first.id);
    expect(dropped.events.map((e) => e.seq), [15, 16]);
    expect(first.events.map((e) => e.seq), [12, 13, 14, 17]);
  });

  test('builds one track per ViewModel instance with stats', () {
    final tracks = model.tracksInOrder;
    expect(tracks.map((t) => t.vm.type), [
      'JournalViewModel',
      'WeightViewModel',
      'FoodSearchViewModel',
    ]);
    final journal = tracks[0];
    expect(journal.key, 'JournalViewModel#1');
    expect(journal.createdAt, isNotNull);
    expect(journal.disposedAt, isNotNull);
    expect(journal.alive, isFalse);
    expect(journal.stats.dispatches, 6);
    expect(journal.stats.errors, 2); // summary timeout + double delete
    expect(journal.stats.watches, 1);
    expect(journal.stats.dropped, 1);
    expect(journal.states.length, greaterThan(2));
    final search = tracks[2];
    expect(search.stats.debounced, 5);
    expect(search.stats.superseded, 1);
    expect(search.stats.durations, hasLength(3));
  });

  test('marks watch flows with their end reason', () {
    final watches = model.flows.values
        .where((f) => f.kind == FlowKind.watch)
        .toList();
    expect(watches, hasLength(2));
    for (final w in watches) {
      expect(w.status, FlowStatus.ended);
      expect(w.endReason, 'disposed');
      expect(w.emissions, isNotEmpty);
      expect(w.durationUs, w.endedAt! - w.requestedAt);
    }
  });

  test('collects errors and reconstructs previous states', () {
    // Two failed results, then the two uncaught errors — no ViewModel, no
    // flow.
    expect(model.errors.map((e) => e.seq), [70, 82, 89, 90]);
    for (final uncaught in model.errors.sublist(2)) {
      expect(uncaught.kind, TraceEventKind.uncaughtError);
      expect(uncaught.vm, isNull);
      expect(uncaught.dispatchId, isNull);
      expect(model.flowOf(uncaught), isNull);
    }
    final change = model.events.firstWhere(
      (e) => e.kind == TraceEventKind.stateChanged,
    );
    final previous = model.previousState(change);
    expect(previous, isNotNull);
    expect(previous!.seq, lessThan(change.seq));
    expect(previous.seq, 2); // the viewModelCreated state
    expect(model.previousState(model.eventAt(2)!), isNull);
  });

  test('handlers come from the header registry', () {
    expect(model.handlers, hasLength(7));
    expect(model.handlers['LogMealCommand']!.handler, 'LogMealHandler');
    expect(model.handlers['WatchDailyJournalQuery']!.kind, 'watch');
  });

  test('eventAt finds events by seq', () {
    expect(model.eventAt(1)!.kind, TraceEventKind.custom);
    expect(model.eventAt(88)!.kind, TraceEventKind.viewModelDisposed);
    expect(model.eventAt(90)!.kind, TraceEventKind.uncaughtError);
    expect(model.eventAt(91), isNull);
    expect(model.eventAt(0), isNull);
  });

  test('applies live batches incrementally and ignores duplicates', () {
    final live = SessionModel(trace.header);
    final half = trace.events.length ~/ 2;
    expect(live.apply(trace.events.sublist(0, half)), half);
    final v1 = live.version;
    expect(live.apply(trace.events.sublist(0, half)), 0);
    expect(live.version, v1);
    expect(live.apply(trace.events.sublist(half)), trace.events.length - half);
    expect(live.flows.length, model.flows.length);
    expect(live.tracks.keys, model.tracks.keys);
    expect(live.errors.length, model.errors.length);
  });

  test('one event at a time gives the same model as the whole trace', () {
    final live = SessionModel(trace.header);
    for (final event in trace.events) {
      live.apply([event]);
    }
    expect(live.version, trace.events.length);
    expect(overviewOf(live).toJson(), overviewOf(model).toJson());
    for (final id in model.flows.keys) {
      expect(live.flows[id]!.toJson(), model.flows[id]!.toJson());
    }
    for (final key in model.tracks.keys) {
      expect(live.tracks[key]!.toJson(), model.tracks[key]!.toJson());
    }
  });

  test('disposal closes flows still open on the ViewModel', () {
    final header = TraceHeader(id: 's', startedAt: DateTime.utc(2026));
    const vm = VmRef(type: 'SearchViewModel', id: 1);
    final live = SessionModel(header)
      ..apply([
        const TraceEvent(
          seq: 1,
          t: 0,
          kind: TraceEventKind.viewModelCreated,
          vm: vm,
          data: {'stateType': 'S', 'state': null},
        ),
        const TraceEvent(
          seq: 2,
          t: 10,
          kind: TraceEventKind.dispatchRequested,
          vm: vm,
          dispatchId: 1,
          data: {
            'message': {'type': 'SearchQuery', 'params': <String, Object?>{}},
            'messageKind': 'read',
            'key': 'SearchQuery',
            'policy': {'type': 'restartable', 'debounceMs': 300},
            'optimistic': false,
          },
        ),
        const TraceEvent(
          seq: 3,
          t: 11,
          kind: TraceEventKind.policyOutcome,
          vm: vm,
          dispatchId: 1,
          data: {'decision': 'debounced'},
        ),
        const TraceEvent(
          seq: 4,
          t: 12,
          kind: TraceEventKind.watchStarted,
          vm: vm,
          dispatchId: 2,
          data: {
            'query': {'type': 'WatchQuery', 'params': <String, Object?>{}},
            'key': 'WatchQuery',
            'replacedPrevious': false,
          },
        ),
        const TraceEvent(
          seq: 5,
          t: 20,
          kind: TraceEventKind.viewModelDisposed,
          vm: vm,
        ),
      ]);
    expect(live.flows[1]!.status, FlowStatus.dropped);
    expect(live.flows[1]!.endedAt, 20);
    expect(live.flows[1]!.events.last.kind, TraceEventKind.viewModelDisposed);
    expect(live.flows[2]!.status, FlowStatus.ended);
    expect(live.flows[2]!.debounceMs, isNull);
    expect(live.flows[1]!.debounceMs, 300);
    expect(live.tracks['SearchViewModel#1']!.alive, isFalse);
  });

  test('messageTypeOf names flow events only', () {
    expect(messageTypeOf(model.eventAt(12)!), 'LogMealCommand');
    expect(messageTypeOf(model.eventAt(14)!), 'LogMealCommand');
    expect(messageTypeOf(model.eventAt(3)!), 'WatchDailyJournalQuery');
    expect(messageTypeOf(model.eventAt(13)!), isNull);
  });

  test('median', () {
    expect(median([]), isNull);
    expect(median([3]), 3);
    expect(median([1, 5, 3]), 3);
    expect(median([4, 1, 3, 2]), 2.5);
  });
}
