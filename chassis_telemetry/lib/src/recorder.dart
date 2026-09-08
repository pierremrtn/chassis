import 'dart:math';

import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/src/encoding/value_encoder.dart';
import 'package:chassis_telemetry/src/sinks/sink.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';
import 'package:flutter/foundation.dart';

/// Version of this package, written in the trace header as the recorder.
/// Kept in sync with `pubspec.yaml` by hand.
const String chassisTelemetryVersion = '0.1.0';

/// The shipped [ChassisTelemetry] implementation: turns every hook call into
/// a [TraceEvent] — envelope (`seq`, `t`, `kind`, `vm`, `dispatchId`) plus
/// a JSON-ready payload encoded by a [ValueEncoder] — and hands it to each
/// [TelemetrySink], synchronously, in order.
///
/// ```dart
/// void main() {
///   final recorder = TelemetryRecorder(
///     sinks: [MemorySink(), if (kDebugMode) LiveSink.localhost()],
///     app: 'evolveme',
///     environment: 'preprod',
///   );
///   Chassis.initialize(AppMediator(...), telemetry: recorder);
///   runApp(const MyApp());
/// }
/// ```
///
/// The session header goes out once, at `Chassis.initialize` (so it carries
/// the mediator's handler registry) or at the first event if the recorder
/// observes something earlier. Sinks are isolated from each other and from
/// the app: a throwing sink is reported through [FlutterError.reportError]
/// and the recording continues.
///
/// The recorder never retains the objects it observes: values are encoded
/// on the spot, bounded and redacted by the [encoder].
final class TelemetryRecorder extends ChassisTelemetry {
  TelemetryRecorder({
    required List<TelemetrySink> sinks,
    this.encoder = const ValueEncoder(),
    String? sessionId,
    String? app,
    String? environment,
    String? device,
    String? platform,
    bool? debug,
    Map<String, String> labels = const {},
  }) : _sinks = List.unmodifiable(sinks),
       _header = TraceHeader(
         id: sessionId ?? _newSessionId(),
         startedAt: DateTime.now().toUtc(),
         app: app,
         environment: environment,
         device: device,
         platform: platform ?? (kIsWeb ? 'web' : defaultTargetPlatform.name),
         debug: debug ?? kDebugMode,
         recorder: 'chassis_telemetry $chassisTelemetryVersion',
         labels: labels,
       ) {
    Telemetry._active = this;
  }

  /// Encodes every payload value (states, events, params, results).
  final ValueEncoder encoder;

  final List<TelemetrySink> _sinks;
  final TraceHeader _header;
  final Stopwatch _clock = Stopwatch()..start();
  int _seq = 0;
  bool _started = false;
  bool _closed = false;

  final Expando<int> _vmIds = Expando<int>('chassis_telemetry.vmId');
  int _vmCounter = 0;

  /// Owner ViewModel of each flow in progress, by dispatchId.
  final Map<int, VmRef> _flows = {};

  List<TraceHandler> _registry = const [];
  Map<String, String> _handlerByMessage = const {};

  /// The session header as it stands: base metadata plus the handler
  /// registry snapshotted at [mediatorInstalled].
  TraceHeader get header => _header.withHandlers(_registry);

  /// Number of events emitted so far.
  int get eventCount => _seq;

  /// Time elapsed since the session started (`t` of the next event).
  Duration get elapsed => _clock.elapsed;

  /// Whether [close] has been called.
  bool get isClosed => _closed;

  /// Records a custom event — infrastructure signals, system events,
  /// business annotations — with a free-form [data] map (encoded and
  /// redacted like any payload). Prefer the ambient [Telemetry.log] from
  /// code that has no reference to the recorder.
  void log(String name, {Map<String, Object?> data = const {}}) {
    _emit(
      TraceEventKind.custom,
      data: {'name': name, 'data': encoder.encodeFields(data)},
    );
  }

  /// Closes every sink. Events observed afterwards are dropped.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (identical(Telemetry._active, this)) Telemetry._active = null;
    await Future.wait([
      for (final sink in _sinks)
        Future<void>.sync(sink.close).catchError((Object error, StackTrace s) {
          _report(error, s, 'while closing ${sink.runtimeType}');
        }),
    ]);
  }

  // ── ChassisTelemetry ────────────────────────────────────────────────────

  @override
  void mediatorInstalled(Mediator mediator) {
    _registry = [
      for (final r in mediator.registrations)
        TraceHandler(
          message: r.messageType.toString(),
          handler: r.handlerType.toString(),
          kind: r.kind.name,
        ),
    ];
    _handlerByMessage = {for (final h in _registry) h.message: h.handler};
    _ensureStarted();
  }

  @override
  void viewModelCreated(ViewModel<Object?, Object?> viewModel) {
    final state = viewModel.state;
    _emit(
      TraceEventKind.viewModelCreated,
      vm: _vmRef(viewModel),
      data: {
        'stateType': state.runtimeType.toString(),
        'state': encoder.encode(state),
      },
    );
  }

  @override
  void viewModelDisposed(ViewModel<Object?, Object?> viewModel) {
    final vm = _vmRef(viewModel);
    _flows.removeWhere((_, owner) => owner == vm);
    _emit(TraceEventKind.viewModelDisposed, vm: vm);
  }

  @override
  void stateChanged(
    ViewModel<Object?, Object?> viewModel,
    Object? previous,
    Object? next,
  ) {
    _emit(
      TraceEventKind.stateChanged,
      vm: _vmRef(viewModel),
      data: {
        'stateType': next.runtimeType.toString(),
        'next': encoder.encode(next),
      },
    );
  }

  @override
  void eventSent(
    ViewModel<Object?, Object?> viewModel,
    Object? event, {
    required bool buffered,
  }) {
    _emit(
      TraceEventKind.eventSent,
      vm: _vmRef(viewModel),
      data: {
        'eventType': event.runtimeType.toString(),
        'event': encoder.encode(event),
        'buffered': buffered,
      },
    );
  }

  @override
  int dispatchRequested(
    ViewModel<Object?, Object?> viewModel,
    Object message,
    DispatchKind kind,
    Object key,
    RunPolicy policy, {
    required bool optimistic,
  }) {
    final id = super.dispatchRequested(
      viewModel,
      message,
      kind,
      key,
      policy,
      optimistic: optimistic,
    );
    final vm = _vmRef(viewModel);
    _flows[id] = vm;
    _emit(
      TraceEventKind.dispatchRequested,
      vm: vm,
      dispatchId: id,
      data: {
        'message': _messageRef(message),
        'messageKind': kind.name,
        'key': key.toString(),
        'policy': _policyJson(policy),
        'optimistic': optimistic,
      },
    );
    return id;
  }

  @override
  void policyOutcome(
    int dispatchId,
    PolicyDecision decision, {
    int? winnerDispatchId,
  }) {
    _emit(
      TraceEventKind.policyOutcome,
      vm: _flows[dispatchId],
      dispatchId: dispatchId,
      data: {
        'decision': decision.name,
        if (winnerDispatchId != null) 'winnerDispatchId': winnerDispatchId,
      },
    );
    // A dropped call never dispatches: its flow ends here.
    if (decision == PolicyDecision.dropped) _flows.remove(dispatchId);
  }

  @override
  void dispatchSent(int dispatchId, Object message) {
    final handler = _handlerByMessage[message.runtimeType.toString()];
    _emit(
      TraceEventKind.dispatchSent,
      vm: _flows[dispatchId],
      dispatchId: dispatchId,
      data: {
        'message': _messageRef(message),
        if (handler != null) 'handler': handler,
      },
    );
  }

  @override
  void resultReceived(
    int dispatchId,
    Async<Object?> result,
    RunInvalidation invalidation, {
    required bool wasOptimistic,
  }) {
    _emit(
      TraceEventKind.resultReceived,
      vm: _flows.remove(dispatchId),
      dispatchId: dispatchId,
      data: {
        'result': encoder.encode(result),
        'invalidation': invalidation.name,
        'wasOptimistic': wasOptimistic,
      },
    );
  }

  @override
  int watchStarted(
    ViewModel<Object?, Object?> viewModel,
    Object query,
    Object key, {
    required bool replacedPrevious,
  }) {
    final id = super.watchStarted(
      viewModel,
      query,
      key,
      replacedPrevious: replacedPrevious,
    );
    final vm = _vmRef(viewModel);
    _flows[id] = vm;
    final handler = _handlerByMessage[query.runtimeType.toString()];
    _emit(
      TraceEventKind.watchStarted,
      vm: vm,
      dispatchId: id,
      data: {
        'query': _messageRef(query),
        'key': key.toString(),
        'replacedPrevious': replacedPrevious,
        if (handler != null) 'handler': handler,
      },
    );
    return id;
  }

  @override
  void watchEmission(int dispatchId, Async<Object?> state) {
    _emit(
      TraceEventKind.watchEmission,
      vm: _flows[dispatchId],
      dispatchId: dispatchId,
      data: {'state': encoder.encode(state)},
    );
  }

  @override
  void watchEnded(int dispatchId, WatchEndReason reason) {
    _emit(
      TraceEventKind.watchEnded,
      vm: _flows.remove(dispatchId),
      dispatchId: dispatchId,
      data: {'reason': reason.name},
    );
  }

  // ── Internals ───────────────────────────────────────────────────────────

  VmRef _vmRef(ViewModel<Object?, Object?> viewModel) => VmRef(
    type: viewModel.runtimeType.toString(),
    id: _vmIds[viewModel] ??= ++_vmCounter,
  );

  Map<String, Object?> _messageRef(Object message) {
    final params = switch (message) {
      Command<Object?>(:final params) => params,
      Query<Object?>(:final params) => params,
      _ => const <String, Object?>{},
    };
    return {
      'type': message.runtimeType.toString(),
      'params': encoder.encodeFields(params),
    };
  }

  static Map<String, Object?> _policyJson(RunPolicy policy) => switch (policy) {
    ConcurrentRunPolicy() => const {'type': 'concurrent'},
    RestartableRunPolicy(:final debounce) => {
      'type': 'restartable',
      'debounceMs': debounce.inMilliseconds,
    },
    DroppableRunPolicy() => const {'type': 'droppable'},
    SequentialRunPolicy() => const {'type': 'sequential'},
  };

  void _ensureStarted() {
    if (_started) return;
    _started = true;
    final header = this.header;
    for (final sink in _sinks) {
      try {
        sink.start(header);
      } catch (error, stack) {
        _report(error, stack, 'while starting ${sink.runtimeType}');
      }
    }
  }

  void _emit(
    TraceEventKind kind, {
    VmRef? vm,
    int? dispatchId,
    Map<String, Object?> data = const {},
  }) {
    if (_closed) return;
    _ensureStarted();
    final event = TraceEvent(
      seq: ++_seq,
      t: _clock.elapsedMicroseconds,
      kind: kind,
      dispatchId: dispatchId,
      vm: vm,
      data: data,
    );
    for (final sink in _sinks) {
      try {
        sink.add(event);
      } catch (error, stack) {
        _report(error, stack, 'while adding an event to ${sink.runtimeType}');
      }
    }
  }

  static void _report(Object error, StackTrace stack, String context) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'chassis_telemetry',
        context: ErrorDescription(context),
      ),
    );
  }

  static final Random _random = Random();

  static String _newSessionId() {
    final now = DateTime.now().toUtc().microsecondsSinceEpoch.toRadixString(36);
    final nonce = _random.nextInt(1 << 30).toRadixString(36).padLeft(6, '0');
    return '$now-$nonce';
  }
}

/// Ambient access to the active [TelemetryRecorder] for custom events.
///
/// The most recently constructed recorder is the active one (cleared by its
/// [TelemetryRecorder.close]); when none is active, [log] is a no-op. This
/// is what infrastructure code uses — an HTTP interceptor marking the
/// session expired, a connectivity listener — since it has no reference to
/// the recorder:
///
/// ```dart
/// Telemetry.log('session.expired', data: {'status': 401});
/// ```
abstract final class Telemetry {
  static TelemetryRecorder? _active;

  /// The active recorder, if any.
  static TelemetryRecorder? get active => _active;

  /// Records a custom event on the active recorder (no-op without one).
  static void log(String name, {Map<String, Object?> data = const {}}) {
    _active?.log(name, data: data);
  }
}
