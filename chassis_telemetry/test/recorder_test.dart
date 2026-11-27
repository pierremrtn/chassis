import 'dart:async';
import 'dart:ui' show ErrorCallback, PlatformDispatcher;

import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// --- Messages carry their operation so tests control timing while dispatch
// stays real. ---

final class IntCommand(final Future<int> Function() action)
    extends Command<int> {
  @override
  Map<String, Object?> get params => {'label': 'int'};
}

final class IntReadQuery(final Future<int> Function() action)
    extends ReadQuery<int>;

final class IntWatchQuery(final Stream<int> stream) extends WatchQuery<int>;

class IntCommandHandler implements CommandHandler<IntCommand, int> {
  @override
  Future<int> run(IntCommand command) => command.action();
}

class IntReadHandler implements ReadHandler<IntReadQuery, int> {
  @override
  Future<int> read(IntReadQuery query) => query.action();
}

class IntWatchHandler implements WatchHandler<IntWatchQuery, int> {
  @override
  Stream<int> watch(IntWatchQuery query) => query.stream;
}

class const CounterState({required final int count}) {
  Map<String, Object?> toJson() => {'count': count};
}

class ProbeViewModel extends ViewModel<CounterState, String> {
  ProbeViewModel() : super(const CounterState(count: 0));

  Future<Async<int>> go(
    Future<int> Function() action, {
    RunPolicy policy = const RunPolicy.concurrent(),
    AsyncData<int>? optimistic,
  }) => run(
    IntCommand(action),
    policy: policy,
    optimistic: optimistic,
    onState: (_) {},
  );

  Future<Async<int>> goRead(Future<int> Function() action) =>
      read(IntReadQuery(action), onState: (_) {});

  WatchHandle look(Stream<int> stream) =>
      watch(IntWatchQuery(stream), onState: (_) {});

  void bump() => setState(CounterState(count: state.count + 1));

  void ping(String event) => sendEvent(event);
}

/// Collects everything a sink receives, for exact assertions.
class RecordingSink implements TelemetrySink {
  TraceHeader? header;
  int starts = 0;
  final List<TraceEvent> events = [];
  bool closed = false;

  @override
  void start(TraceHeader header) {
    starts++;
    this.header = header;
  }

  @override
  void add(TraceEvent event) => events.add(event);

  @override
  Future<void> close() async => closed = true;

  /// `kind[#dispatchId][ vm]` per event — the sequence under test.
  List<String> get summary => [
    for (final e in events)
      '${e.kind.name}'
          '${e.dispatchId == null ? '' : '#${e.dispatchId}'}'
          '${e.vm == null ? '' : ' ${e.vm}'}',
  ];
}

class ThrowingSink implements TelemetrySink {
  @override
  void start(TraceHeader header) => throw StateError('start bug');

  @override
  void add(TraceEvent event) => throw StateError('add bug');

  @override
  Future<void> close() => throw StateError('close bug');
}

void main() {
  late Mediator mediator;
  late RecordingSink sink;
  late TelemetryRecorder recorder;

  setUp(() {
    mediator = Mediator()
      ..registerCommandHandler(IntCommandHandler())
      ..registerQueryHandler(IntReadHandler())
      ..registerQueryHandler(IntWatchHandler());
    sink = RecordingSink();
    recorder = TelemetryRecorder(
      sinks: [sink],
      sessionId: 'test-session',
      app: 'probe',
      environment: 'test',
      device: 'vm',
      platform: 'test',
      debug: true,
      staticMap: const {
        'format': 'chassis-map',
        'version': 1,
        'package': 'probe',
        'nodes': [],
        'edges': [],
      },
    );
    Chassis.initialize(mediator, telemetry: recorder);
  });

  tearDown(() async {
    // Hands the error handlers back (the capture is on by default).
    await recorder.close();
    Chassis.reset();
  });

  group('session header', () {
    test('is emitted once, at initialize, with the handler registry', () {
      expect(sink.starts, 1);
      final header = sink.header!;
      expect(header.id, 'test-session');
      expect(header.app, 'probe');
      expect(header.environment, 'test');
      expect(header.device, 'vm');
      expect(header.platform, 'test');
      expect(header.debug, isTrue);
      expect(header.staticMap?['package'], 'probe');
      expect(sink.starts, 1); // Map and registry share the initialization.
      expect(header.recorder, 'chassis_telemetry $chassisTelemetryVersion');
      expect(header.handlers, [
        const TraceHandler(
          message: 'IntCommand',
          handler: 'IntCommandHandler',
          kind: 'command',
        ),
        const TraceHandler(
          message: 'IntReadQuery',
          handler: 'IntReadHandler',
          kind: 'read',
        ),
        const TraceHandler(
          message: 'IntWatchQuery',
          handler: 'IntWatchHandler',
          kind: 'watch',
        ),
      ]);
      // Later events do not re-start the session.
      ProbeViewModel().dispose();
      expect(sink.starts, 1);
    });

    test('is emitted at the first event when nothing installed it', () {
      final lateSink = RecordingSink();
      final standalone = TelemetryRecorder(sinks: [lateSink]);
      addTearDown(standalone.close);
      expect(lateSink.starts, 0);
      standalone.log('boot');
      expect(lateSink.starts, 1);
      expect(lateSink.header!.handlers, isEmpty);
      expect(lateSink.header!.platform, isNotNull);
      expect(lateSink.header!.debug, kDebugMode);
    });

    test('session ids are unique by default', () {
      final a = TelemetryRecorder(sinks: const []);
      final b = TelemetryRecorder(sinks: const []);
      addTearDown(a.close);
      addTearDown(b.close);
      expect(a.header.id, isNot(b.header.id));
    });
  });

  group('envelope', () {
    test('seq is dense from 1 and t is monotone', () async {
      final vm = ProbeViewModel();
      vm.bump();
      await vm.go(() async => 1);
      vm.dispose();
      expect(
        [for (final e in sink.events) e.seq],
        [for (var i = 1; i <= sink.events.length; i++) i],
      );
      for (var i = 1; i < sink.events.length; i++) {
        expect(sink.events[i].t, greaterThanOrEqualTo(sink.events[i - 1].t));
      }
      expect(recorder.eventCount, sink.events.length);
    });

    test('ViewModel instances are numbered per session, by creation', () {
      final a = ProbeViewModel();
      final b = ProbeViewModel();
      a.bump();
      b.bump();
      a.bump();
      expect(sink.summary, [
        'viewModelCreated ProbeViewModel#1',
        'viewModelCreated ProbeViewModel#2',
        'stateChanged ProbeViewModel#1',
        'stateChanged ProbeViewModel#2',
        'stateChanged ProbeViewModel#1',
      ]);
    });
  });

  group('ViewModel events', () {
    test('creation carries the initial state, disposal closes the track', () {
      final vm = ProbeViewModel();
      vm.dispose();
      final created = sink.events.first;
      expect(created.kind, TraceEventKind.viewModelCreated);
      expect(created.data, {
        'stateType': 'CounterState',
        'state': {r'$type': 'CounterState', 'count': 0},
      });
      expect(sink.events.last.kind, TraceEventKind.viewModelDisposed);
      expect(sink.events.last.data, isEmpty);
    });

    test('stateChanged carries the next state only', () {
      ProbeViewModel().bump();
      final changed = sink.events.last;
      expect(changed.kind, TraceEventKind.stateChanged);
      expect(changed.data, {
        'stateType': 'CounterState',
        'next': {r'$type': 'CounterState', 'count': 1},
      });
    });

    test('eventSent carries the event and its buffering', () {
      final vm = ProbeViewModel();
      vm.ping('first'); // no listener yet → buffered
      vm.events.listen((_) {});
      vm.ping('second');
      final sent = sink.events.where((e) => e.kind == TraceEventKind.eventSent);
      expect(sent.map((e) => e.data), [
        {'eventType': 'String', 'event': 'first', 'buffered': true},
        {'eventType': 'String', 'event': 'second', 'buffered': false},
      ]);
    });
  });

  group('run / read flows', () {
    test('a concurrent run: requested → immediate → sent → result', () async {
      final vm = ProbeViewModel();
      await vm.go(() async => 7);
      expect(sink.summary.skip(1), [
        'dispatchRequested#1 ProbeViewModel#1',
        'policyOutcome#1 ProbeViewModel#1',
        'dispatchSent#1 ProbeViewModel#1',
        'resultReceived#1 ProbeViewModel#1',
      ]);
      final [requested, policy, sent, result] = sink.events.skip(1).toList();
      expect(requested.data, {
        'message': {
          'type': 'IntCommand',
          'params': {'label': 'int'},
        },
        'messageKind': 'command',
        'key': 'IntCommand',
        'policy': {'type': 'concurrent'},
        'optimistic': false,
      });
      expect(policy.data, {'decision': 'immediate'});
      expect(sent.data, {
        'message': {
          'type': 'IntCommand',
          'params': {'label': 'int'},
        },
        'handler': 'IntCommandHandler',
      });
      expect(result.data, {
        'result': {r'$type': 'AsyncData<int>', 'value': 7},
        'invalidation': 'none',
        'wasOptimistic': false,
      });
    });

    test('a read names its kind and handler', () async {
      await ProbeViewModel().goRead(() async => 1);
      final requested = sink.events[1];
      expect(requested.data['messageKind'], 'read');
      expect(sink.events[3].data['handler'], 'IntReadHandler');
    });

    test('failures are AsyncError payloads with the error described', () async {
      await ProbeViewModel().go(() async => throw StateError('down'));
      final result = sink.events.last.data['result'] as Map;
      expect(result[r'$type'], 'AsyncError<int>');
      expect(result['error'], {
        r'$type': 'StateError',
        r'$repr': 'Bad state: down',
      });
      expect(result['stackTrace'], isA<String>());
    });

    test(
      'policies are described and a dropped flow ends at the outcome',
      () async {
        final vm = ProbeViewModel();
        final gate = Completer<int>();
        final first = vm.go(
          () => gate.future,
          policy: const RunPolicy.droppable(),
        );
        final second = vm.go(
          () async => 9,
          policy: const RunPolicy.droppable(),
        );
        gate.complete(1);
        await Future.wait([first, second]);
        expect(sink.summary.skip(1), [
          'dispatchRequested#1 ProbeViewModel#1',
          'policyOutcome#1 ProbeViewModel#1',
          'dispatchSent#1 ProbeViewModel#1',
          'dispatchRequested#2 ProbeViewModel#1',
          'policyOutcome#2 ProbeViewModel#1',
          'resultReceived#1 ProbeViewModel#1',
        ]);
        expect(sink.events[1].data['policy'], {'type': 'droppable'});
        expect(sink.events[5].data, {
          'decision': 'dropped',
          'winnerDispatchId': 1,
        });
      },
    );

    test('restartable debounce is described with its window', () async {
      final vm = ProbeViewModel();
      final f = vm.go(
        () async => 1,
        policy: const RunPolicy.restartable(
          debounce: Duration(milliseconds: 5),
        ),
      );
      await f;
      expect(sink.events[1].data['policy'], {
        'type': 'restartable',
        'debounceMs': 5,
      });
      expect(sink.events[2].data, {'decision': 'debounced'});
    });

    test('an optimistic run is flagged on request and result', () async {
      await ProbeViewModel().go(() async => 2, optimistic: const AsyncData(2));
      expect(sink.events[1].data['optimistic'], isTrue);
      expect(sink.events.last.data['wasOptimistic'], isTrue);
    });
  });

  group('watch flows', () {
    test('started → emissions → ended, with the handler named', () async {
      final vm = ProbeViewModel();
      final controller = StreamController<int>();
      vm.look(controller.stream);
      controller.add(1);
      controller.addError(StateError('soft'));
      await controller.close();
      await Future<void>.delayed(Duration.zero);
      expect(sink.summary.skip(1), [
        'watchStarted#1 ProbeViewModel#1',
        'watchEmission#1 ProbeViewModel#1',
        'watchEmission#1 ProbeViewModel#1',
        'watchEnded#1 ProbeViewModel#1',
      ]);
      expect(sink.events[1].data, {
        'query': {'type': 'IntWatchQuery', 'params': <String, Object?>{}},
        'key': 'IntWatchQuery',
        'replacedPrevious': false,
        'handler': 'IntWatchHandler',
      });
      expect(sink.events[2].data['state'], {
        r'$type': 'AsyncData<int>',
        'value': 1,
      });
      expect(
        (sink.events[3].data['state'] as Map)[r'$type'],
        'AsyncError<int>',
      );
      expect(sink.events[4].data, {'reason': 'done'});
    });

    test('disposal ends active watches then the ViewModel', () {
      final vm = ProbeViewModel();
      vm.look(StreamController<int>().stream);
      vm.dispose();
      expect(sink.summary.skip(2), [
        'watchEnded#1 ProbeViewModel#1',
        'viewModelDisposed ProbeViewModel#1',
      ]);
      expect(sink.events.last.data, isEmpty);
      expect(sink.events[2].data, {'reason': 'disposed'});
    });
  });

  group('custom events', () {
    test('log records name and encoded data, through the facade too', () {
      recorder.log('session.expired', data: {'status': 401, 'token': 'x'});
      Telemetry.log('connectivity', data: {'online': false});
      expect(sink.summary, ['custom', 'custom']);
      expect(sink.events[0].data, {
        'name': 'session.expired',
        'data': {
          'status': 401,
          'token': {r'$redacted': true},
        },
      });
      expect(sink.events[1].data, {
        'name': 'connectivity',
        'data': {'online': false},
      });
      expect(sink.events[0].vm, isNull);
      expect(sink.events[0].dispatchId, isNull);
    });

    test(
      'the facade targets the most recent recorder until it closes',
      () async {
        expect(Telemetry.active, same(recorder));
        await recorder.close();
        expect(Telemetry.active, isNull);
        Telemetry.log('dropped'); // no-op
        expect(sink.events, isEmpty);
      },
    );
  });

  group('uncaught errors', () {
    // The handlers in place before the recorder: what it must chain onto
    // and hand back.
    final reported = <FlutterErrorDetails>[];
    final platformSeen = <Object>[];
    late FlutterExceptionHandler? previousOnError;
    late ErrorCallback? previousPlatformOnError;
    late ErrorCallback platformHandler;

    setUp(() {
      reported.clear();
      platformSeen.clear();
      previousOnError = FlutterError.onError;
      previousPlatformOnError = PlatformDispatcher.instance.onError;
      FlutterError.onError = reported.add;
      platformHandler = (error, stack) {
        platformSeen.add(error);
        return true;
      };
      PlatformDispatcher.instance.onError = platformHandler;
    });

    tearDown(() {
      FlutterError.onError = previousOnError;
      PlatformDispatcher.instance.onError = previousPlatformOnError;
    });

    TelemetryRecorder capturing(
      RecordingSink sink, {
      Duration window = const Duration(seconds: 1),
    }) {
      final r = TelemetryRecorder(
        sinks: [sink],
        sessionId: 'errors',
        errorRepeatWindow: window,
      );
      addTearDown(r.close);
      return r;
    }

    test('a framework error is recorded with its context, then handed on', () {
      final errors = RecordingSink();
      capturing(errors);
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: StateError('widget bug'),
          stack: StackTrace.current,
          library: 'widgets library',
          context: ErrorDescription('building Probe'),
        ),
      );
      expect(errors.summary, ['uncaughtError']);
      final event = errors.events.single;
      expect(event.vm, isNull);
      expect(event.dispatchId, isNull);
      final data = event.data;
      expect(data['source'], 'framework');
      expect(data['library'], 'widgets library');
      expect(data['context'], 'building Probe');
      expect(data['fatal'], isTrue);
      expect(data['coalesced'], 0);
      expect((data['error'] as Map)[r'$type'], 'StateError');
      expect((data['error'] as Map)[r'$repr'], 'Bad state: widget bug');
      expect(data['stackTrace'], isA<String>());
      // The handler that was there still ran.
      expect(reported.map((d) => d.exception), [isA<StateError>()]);
    });

    test('an isolate error is recorded; the previous handler decides', () {
      final errors = RecordingSink();
      capturing(errors);
      final handled = PlatformDispatcher.instance.onError!(
        const FormatException('bad payload'),
        StackTrace.current,
      );
      expect(handled, isTrue);
      expect(platformSeen, [isA<FormatException>()]);
      final data = errors.events.single.data;
      expect(data['source'], 'isolate');
      expect(data['fatal'], isFalse);
      expect(data.containsKey('library'), isFalse);
      expect(data.containsKey('context'), isFalse);
    });

    test('a silent framework error is handed on, not recorded', () {
      final errors = RecordingSink();
      capturing(errors);
      FlutterError.reportError(
        FlutterErrorDetails(exception: StateError('quiet'), silent: true),
      );
      expect(errors.events, isEmpty);
      expect(reported, hasLength(1));
    });

    test('identical errors within the window are coalesced', () async {
      final errors = RecordingSink();
      final r = capturing(errors, window: const Duration(milliseconds: 50));
      final same = StateError('same');
      for (var i = 0; i < 3; i++) {
        r.recordError(same, null);
      }
      expect(errors.events, hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      r.recordError(same, null);
      expect(errors.events, hasLength(2));
      expect(errors.events.last.data['coalesced'], 2);
      // Another message is another signature.
      r.recordError(StateError('other'), null);
      expect(errors.events, hasLength(3));
      expect(errors.events.last.data['coalesced'], 0);
    });

    test('Telemetry.error records on the active recorder as manual', () {
      final errors = RecordingSink();
      capturing(errors);
      Telemetry.error(
        const FormatException('bad payload'),
        StackTrace.current,
        context: 'parsing the feed',
      );
      final data = errors.events.single.data;
      expect(data['source'], 'manual');
      expect(data['context'], 'parsing the feed');
      expect(data['fatal'], isFalse);
    });

    test('a throwing sink while recording an error does not loop', () {
      final errors = RecordingSink();
      final r = TelemetryRecorder(sinks: [ThrowingSink(), errors]);
      addTearDown(r.close);
      FlutterError.reportError(FlutterErrorDetails(exception: StateError('x')));
      // The sound sink got the error; the throwing sink's two failures
      // (start, add) and the original error reached the previous handler,
      // once each.
      expect(errors.summary, ['uncaughtError']);
      expect(reported.map((d) => d.library), [
        'chassis_telemetry',
        'chassis_telemetry',
        'Flutter framework',
      ]);
    });

    test('close hands the handlers back; nothing is recorded after', () async {
      final errors = RecordingSink();
      final r = capturing(errors);
      expect(FlutterError.onError, isNot(reported.add));
      await r.close();
      expect(FlutterError.onError, reported.add);
      expect(PlatformDispatcher.instance.onError, same(platformHandler));
      FlutterError.reportError(FlutterErrorDetails(exception: StateError('x')));
      expect(errors.events, isEmpty);
      expect(reported, hasLength(1));
    });

    test('the recorder\'s own reports are handed on, not recorded', () {
      final errors = RecordingSink();
      final r = TelemetryRecorder(sinks: [ThrowingSink(), errors]);
      addTearDown(r.close);
      r.log('boot');
      // The throwing sink failed at start and at add: both reached the
      // previous handler as chassis_telemetry reports, and the sound sink
      // holds the custom event only — no uncaughtError about the sink.
      expect(errors.summary, ['custom']);
      expect(reported.map((d) => d.library), [
        'chassis_telemetry',
        'chassis_telemetry',
      ]);
    });

    test('opted out, the handlers are untouched', () {
      final r = TelemetryRecorder(
        sinks: [RecordingSink()],
        captureUncaughtErrors: false,
      );
      addTearDown(r.close);
      expect(FlutterError.onError, reported.add);
      expect(PlatformDispatcher.instance.onError, same(platformHandler));
      FlutterError.reportError(FlutterErrorDetails(exception: StateError('x')));
      expect(reported, hasLength(1));
    });
  });

  group('sinks', () {
    test('a throwing sink is reported and isolated', () async {
      final reported = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = reported.add;
      try {
        final good = RecordingSink();
        final r = TelemetryRecorder(sinks: [ThrowingSink(), good]);
        Chassis.initialize(mediator, telemetry: r);
        final vm = ProbeViewModel();
        vm.bump();
        await r.close();
        expect(good.starts, 1);
        expect(good.summary, [
          'viewModelCreated ProbeViewModel#1',
          'stateChanged ProbeViewModel#1',
        ]);
        expect(good.closed, isTrue);
      } finally {
        FlutterError.onError = previous;
      }
      // start + 2 adds + close, all from chassis_telemetry.
      expect(reported, hasLength(4));
      expect(reported.map((d) => d.library).toSet(), {'chassis_telemetry'});
    });

    test('events after close are dropped', () async {
      await recorder.close();
      expect(sink.closed, isTrue);
      ProbeViewModel().bump();
      expect(sink.events, isEmpty);
      expect(recorder.isClosed, isTrue);
    });
  });
}
