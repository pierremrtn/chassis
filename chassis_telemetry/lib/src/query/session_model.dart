import 'package:chassis_telemetry/src/query/value.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';

/// The kind of a flow: a command run, a read, or a watch subscription.
enum FlowKind {
  command,
  read,
  watch;

  /// Parses the `messageKind` of a `dispatchRequested` event.
  static FlowKind parse(String? name) => switch (name) {
    'read' => FlowKind.read,
    'watch' => FlowKind.watch,
    _ => FlowKind.command,
  };
}

/// Where a flow stands.
enum FlowStatus {
  /// run/read: requested, not yet dispatched (debounced or queued).
  requested,

  /// run/read: dispatched, awaiting the result.
  inflight,

  /// run/read: result received (data).
  done,

  /// run/read: result received (error); watch: the last emission was an
  /// error.
  failed,

  /// run/read: the policy dropped it (or the ViewModel was disposed before
  /// it dispatched).
  dropped,

  /// watch: live subscription.
  active,

  /// watch: ended.
  ended,

  /// watch: never live.
  failedToStart;

  /// Whether the flow can still receive events.
  bool get open =>
      this == FlowStatus.requested ||
      this == FlowStatus.inflight ||
      this == FlowStatus.active;
}

/// One emission of a watch flow.
class const Emission({
  required final int seq,
  required final int t,

  /// The encoded `AsyncValue` (`AsyncData` or `AsyncError`).
  required final Object? state,
}) {
  Map<String, Object?> toJson() => {'seq': seq, 't': t, 'state': state};
}

/// One state of a ViewModel: its initial state (`viewModelCreated`) or a
/// `stateChanged`.
class const StateSnapshot({
  required final int seq,
  required final int t,
  required final String stateType,
  required final Object? value,
}) {
  Map<String, Object?> toJson() => {
    'seq': seq,
    't': t,
    'stateType': stateType,
    'value': value,
  };
}

/// A run, read, or watch, identified by its `dispatchId`: every event of
/// the flow in order, and what they add up to.
class Flow({
  required final int id,
  required final FlowKind kind,
  required final VmRef vm,
  required final String messageType,
  required final Map<String, Object?> params,
  required final String key,

  /// run/read: the `RunPolicy` as encoded (`{type, debounceMs?}`).
  final Map<String, Object?>? policy,

  /// run/read: whether an optimistic value was given.
  final bool? optimistic,

  /// watch: whether an active watch on the same key was cancelled.
  final bool? replacedPrevious,

  /// `t` of `dispatchRequested` / `watchStarted`.
  required final int requestedAt,
  required FlowStatus status,
  required TraceEvent first,
  String? handler,
}) {
  /// The handler type, from the session's registry or `dispatchSent`.
  String? handler = handler;

  /// The `RunPolicy` decision (`immediate`, `debounced`, `dropped`,
  /// `queued`), once `policyOutcome` arrived.
  String? decision;

  /// For a dropped request: the run whose result it rides.
  int? winnerDispatchId;

  /// `t` of `dispatchSent`.
  int? sentAt;

  /// `t` of `resultReceived`.
  int? resultAt;

  /// The encoded result (`AsyncData` or `AsyncError`).
  Object? result;

  /// `none`, `superseded`, or `disposed`.
  String? invalidation;
  bool? wasOptimistic;

  /// watch: every emission, in order.
  final List<Emission> emissions = [];

  /// `t` of the event that closed the flow.
  int? endedAt;

  /// watch: `done`, `cancelled`, `replaced`, `disposed`, `failedToStart`.
  String? endReason;

  /// Every event of the flow, in `seq` order.
  final List<TraceEvent> events = [first];
  FlowStatus status = status;

  /// run/read: `resultAt − sentAt`; watch: `endedAt − requestedAt`.
  int? durationUs;

  /// Whether the flow carries an error (a failed result, or an error as
  /// the last watch emission).
  bool error = false;

  /// The policy type (`concurrent`, `droppable`, `sequential`,
  /// `restartable`), or null for a watch.
  String? get policyType => policy?['type'] as String?;

  /// The debounce window of the policy, in milliseconds, when set.
  int? get debounceMs => (policy?['debounceMs'] as num?)?.toInt();

  /// run/read: the wait between the request and the dispatch.
  int? get waitUs => sentAt == null ? null : sentAt! - requestedAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.name,
    'vm': vm.toJson(),
    'messageType': messageType,
    'params': params,
    'key': key,
    if (policy != null) 'policy': policy,
    if (optimistic != null) 'optimistic': optimistic,
    if (replacedPrevious != null) 'replacedPrevious': replacedPrevious,
    if (handler != null) 'handler': handler,
    'requestedAt': requestedAt,
    if (decision != null) 'decision': decision,
    if (winnerDispatchId != null) 'winnerDispatchId': winnerDispatchId,
    if (sentAt != null) 'sentAt': sentAt,
    if (resultAt != null) 'resultAt': resultAt,
    if (result != null) 'result': result,
    if (invalidation != null) 'invalidation': invalidation,
    if (wasOptimistic != null) 'wasOptimistic': wasOptimistic,
    if (emissions.isNotEmpty)
      'emissions': [for (final e in emissions) e.toJson()],
    if (endedAt != null) 'endedAt': endedAt,
    if (endReason != null) 'endReason': endReason,
    'status': status.name,
    if (durationUs != null) 'durationUs': durationUs,
    'error': error,
    'events': [for (final e in events) e.seq],
  };
}

/// Per-ViewModel counters.
class TrackStats {
  int dispatches = 0;
  int errors = 0;
  int watches = 0;
  int debounced = 0;
  int dropped = 0;
  int superseded = 0;

  /// Durations of the completed runs/reads, in microseconds.
  final List<int> durations = [];

  Map<String, Object?> toJson() => {
    'dispatches': dispatches,
    'errors': errors,
    'watches': watches,
    'debounced': debounced,
    'dropped': dropped,
    'superseded': superseded,
    'medianDurationUs': median(durations),
  };
}

/// One ViewModel instance: its flows, state history, and events.
class Track({required final String key, required final VmRef vm}) {
  /// `t` of `viewModelCreated` — null when the trace starts after it.
  int? createdAt;

  /// `t` of `viewModelDisposed`.
  int? disposedAt;
  final List<Flow> flows = [];

  /// The state history: the initial state, then every `stateChanged`.
  final List<StateSnapshot> states = [];

  /// The `eventSent` events of this ViewModel.
  final List<TraceEvent> sentEvents = [];

  /// Every event attributed to this ViewModel, in `seq` order — including
  /// its flows' events.
  final List<TraceEvent> events = [];
  final TrackStats stats = TrackStats();

  /// Whether the ViewModel has not been disposed.
  bool get alive => disposedAt == null;

  /// The latest state, or null when none was recorded.
  StateSnapshot? get lastState => states.isEmpty ? null : states.last;

  /// The last state at or before [t].
  StateSnapshot? stateAt(int t) {
    StateSnapshot? last;
    for (final s in states) {
      if (s.t > t) break;
      last = s;
    }
    return last;
  }

  /// The last state at or before [seq].
  StateSnapshot? stateAtSeq(int seq) {
    StateSnapshot? last;
    for (final s in states) {
      if (s.seq > seq) break;
      last = s;
    }
    return last;
  }

  Map<String, Object?> toJson() => {
    'vm': vm.toJson(),
    'alive': alive,
    if (createdAt != null) 'createdAt': createdAt,
    if (disposedAt != null) 'disposedAt': disposedAt,
    'flows': [for (final f in flows) f.id],
    'states': states.length,
    'sentEvents': sentEvents.length,
    'events': events.length,
    'stats': stats.toJson(),
  };
}

/// One entry of the handler registry: the handler type and its kind.
class const HandlerEntry({
  required final String handler,

  /// `command`, `read`, or `watch`.
  required final String kind,
});

/// The key of a ViewModel instance in [SessionModel.tracks]: `Type#id`.
String vmKey(VmRef vm) => '${vm.type}#${vm.id}';

/// The median of [values], or null when empty.
double? median(List<int> values) {
  if (values.isEmpty) return null;
  final sorted = List.of(values)..sort();
  final mid = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[mid].toDouble()
      : (sorted[mid - 1] + sorted[mid]) / 2;
}

/// The derived model of a session: events grouped into flows (by
/// `dispatchId`) and tracks (by ViewModel instance), state histories,
/// errors — built from a whole trace ([SessionModel.build]) or fed
/// incrementally as live batches arrive ([apply]).
///
/// This is the Dart port of the viewer's `model/session.ts`: the viewer and
/// the query CLI derive the same flows, statuses, and counts from the same
/// trace. The model is mutable and versioned: [version] increases on every
/// batch that applied at least one event.
class SessionModel(final TraceHeader header) {
  /// Builds the model of a complete trace.
  factory SessionModel.build(Trace trace) =>
      SessionModel(trace.header)..apply(trace.events);

  /// Every applied event, in `seq` order.
  final List<TraceEvent> events = [];

  /// Flows by `dispatchId`.
  final Map<int, Flow> flows = {};

  /// Tracks by [vmKey], in creation order.
  final Map<String, Track> tracks = {};

  /// Message type → handler, from the header's registry.
  late final Map<String, HandlerEntry> handlers = {
    for (final h in header.handlers)
      h.message: HandlerEntry(handler: h.handler, kind: h.kind),
  };

  /// `resultReceived` / `watchEmission` events carrying an `AsyncError` —
  /// a flow's failure — and `uncaughtError` events, in `seq` order.
  final List<TraceEvent> errors = [];

  /// `t` of the last event.
  int endT = 0;

  /// `seq` of the last event.
  int lastSeq = 0;

  /// Bumped by every [apply] that applied at least one event.
  int version = 0;

  /// Appends [events] (already in `seq` order); events already applied
  /// (`seq ≤ lastSeq`) are ignored. Returns how many were applied.
  int apply(Iterable<TraceEvent> events) {
    var applied = 0;
    for (final event in events) {
      if (event.seq <= lastSeq) continue;
      _applyEvent(event);
      applied++;
    }
    if (applied > 0) version++;
    return applied;
  }

  /// The track of a ViewModel instance, if it appeared in the session.
  Track? trackOf(VmRef vm) => tracks[vmKey(vm)];

  /// Tracks in creation order (then by instance id).
  List<Track> get tracksInOrder {
    final list = tracks.values.toList();
    list.sort((a, b) {
      final byCreation = (a.createdAt ?? 0).compareTo(b.createdAt ?? 0);
      return byCreation != 0 ? byCreation : a.vm.id.compareTo(b.vm.id);
    });
    return list;
  }

  /// The flow an event belongs to, if any.
  Flow? flowOf(TraceEvent event) =>
      event.dispatchId == null ? null : flows[event.dispatchId];

  /// The event with this `seq`, or null.
  TraceEvent? eventAt(int seq) {
    var low = 0;
    var high = events.length - 1;
    while (low <= high) {
      final mid = (low + high) ~/ 2;
      final candidate = events[mid].seq;
      if (candidate == seq) return events[mid];
      if (candidate < seq) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return null;
  }

  /// The ViewModel's state before [event] (a `stateChanged`), or null when
  /// it is the first state recorded.
  StateSnapshot? previousState(TraceEvent event) {
    if (event.kind != TraceEventKind.stateChanged || event.vm == null) {
      return null;
    }
    final track = trackOf(event.vm!);
    if (track == null) return null;
    final i = track.states.indexWhere((s) => s.seq == event.seq);
    return i > 0 ? track.states[i - 1] : null;
  }

  Track _trackFor(VmRef vm) =>
      tracks.putIfAbsent(vmKey(vm), () => Track(key: vmKey(vm), vm: vm));

  void _applyEvent(TraceEvent event) {
    events.add(event);
    lastSeq = event.seq;
    if (event.t > endT) endT = event.t;

    final vm = event.vm;
    final track = vm == null ? null : _trackFor(vm);
    track?.events.add(event);
    final data = event.data;

    switch (event.kind) {
      case TraceEventKind.viewModelCreated:
        if (track == null) break;
        track.createdAt = event.t;
        track.states.add(
          StateSnapshot(
            seq: event.seq,
            t: event.t,
            stateType: data['stateType'] as String? ?? '',
            value: data['state'],
          ),
        );
      case TraceEventKind.viewModelDisposed:
        if (track == null) break;
        track.disposedAt = event.t;
        // Flows still open on this ViewModel end here (a debounced run
        // that never dispatched, a watch without its end event).
        for (final flow in track.flows) {
          if (flow.status.open) {
            flow.status = flow.kind == FlowKind.watch
                ? FlowStatus.ended
                : FlowStatus.dropped;
            flow.endedAt ??= event.t;
            flow.events.add(event);
          }
        }
      case TraceEventKind.stateChanged:
        if (track == null) break;
        track.states.add(
          StateSnapshot(
            seq: event.seq,
            t: event.t,
            stateType: data['stateType'] as String? ?? '',
            value: data['next'],
          ),
        );
      case TraceEventKind.eventSent:
        track?.sentEvents.add(event);
      case TraceEventKind.dispatchRequested:
        if (vm == null) break;
        final message = asObject(data['message']) ?? const {};
        final flow = Flow(
          id: event.dispatchId ?? 0,
          kind: FlowKind.parse(data['messageKind'] as String?),
          vm: vm,
          messageType: message['type'] as String? ?? '',
          params: asObject(message['params']) ?? const {},
          key: data['key'] as String? ?? '',
          policy: asObject(data['policy']),
          optimistic: data['optimistic'] as bool?,
          requestedAt: event.t,
          status: FlowStatus.requested,
          first: event,
          handler: handlers[message['type']]?.handler,
        );
        flows[flow.id] = flow;
        track!.flows.add(flow);
        track.stats.dispatches++;
      case TraceEventKind.policyOutcome:
        final flow = flowOf(event);
        if (flow == null) break;
        flow.events.add(event);
        flow.decision = data['decision'] as String?;
        flow.winnerDispatchId = (data['winnerDispatchId'] as num?)?.toInt();
        final owner = trackOf(flow.vm);
        if (flow.decision == 'dropped') {
          flow.status = FlowStatus.dropped;
          flow.endedAt = event.t;
          owner?.stats.dropped++;
        } else if (flow.decision == 'debounced') {
          owner?.stats.debounced++;
        }
        _attributeToTrack(event, flow);
      case TraceEventKind.dispatchSent:
        final flow = flowOf(event);
        if (flow == null) break;
        flow.events.add(event);
        flow.sentAt = event.t;
        flow.status = FlowStatus.inflight;
        final handler = data['handler'];
        if (handler is String) flow.handler = handler;
        _attributeToTrack(event, flow);
      case TraceEventKind.resultReceived:
        final flow = flowOf(event);
        if (flow == null) break;
        flow.events.add(event);
        flow.resultAt = event.t;
        flow.result = data['result'];
        flow.invalidation = data['invalidation'] as String?;
        flow.wasOptimistic = data['wasOptimistic'] as bool?;
        flow.error = isAsyncError(flow.result);
        flow.status = flow.error ? FlowStatus.failed : FlowStatus.done;
        flow.endedAt = event.t;
        if (flow.sentAt != null) flow.durationUs = event.t - flow.sentAt!;
        final owner = trackOf(flow.vm);
        if (owner != null) {
          if (flow.error) owner.stats.errors++;
          if (flow.durationUs != null) {
            owner.stats.durations.add(flow.durationUs!);
          }
          if (flow.invalidation == 'superseded') owner.stats.superseded++;
        }
        if (flow.error) errors.add(event);
        _attributeToTrack(event, flow);
      case TraceEventKind.watchStarted:
        if (vm == null) break;
        final query = asObject(data['query']) ?? const {};
        final type = query['type'] as String? ?? '';
        final flow = Flow(
          id: event.dispatchId ?? 0,
          kind: FlowKind.watch,
          vm: vm,
          messageType: type,
          params: asObject(query['params']) ?? const {},
          key: data['key'] as String? ?? '',
          replacedPrevious: data['replacedPrevious'] as bool?,
          requestedAt: event.t,
          status: FlowStatus.active,
          first: event,
          handler: data['handler'] as String? ?? handlers[type]?.handler,
        );
        flows[flow.id] = flow;
        track!.flows.add(flow);
        track.stats.watches++;
      case TraceEventKind.watchEmission:
        final flow = flowOf(event);
        if (flow == null) break;
        flow.events.add(event);
        flow.emissions.add(
          Emission(seq: event.seq, t: event.t, state: data['state']),
        );
        final error = isAsyncError(data['state']);
        flow.error = error;
        if (error) {
          errors.add(event);
          trackOf(flow.vm)?.stats.errors++;
        }
        _attributeToTrack(event, flow);
      case TraceEventKind.watchEnded:
        final flow = flowOf(event);
        if (flow == null) break;
        flow.events.add(event);
        flow.endedAt = event.t;
        flow.endReason = data['reason'] as String?;
        flow.status = flow.endReason == 'failedToStart'
            ? FlowStatus.failedToStart
            : FlowStatus.ended;
        flow.durationUs = event.t - flow.requestedAt;
        _attributeToTrack(event, flow);
      case TraceEventKind.custom:
        break;
      case TraceEventKind.uncaughtError:
        errors.add(event);
    }
  }

  /// Flow events that arrived without a `vm` still belong to the flow's
  /// track.
  void _attributeToTrack(TraceEvent event, Flow flow) {
    if (event.vm != null) return;
    trackOf(flow.vm)?.events.add(event);
  }
}

/// The message type of a flow event (`dispatchRequested`, `dispatchSent`,
/// `watchStarted`), or null.
String? messageTypeOf(TraceEvent event) => switch (event.kind) {
  TraceEventKind.dispatchRequested || TraceEventKind.dispatchSent =>
    asObject(event.data['message'])?['type'] as String?,
  TraceEventKind.watchStarted =>
    asObject(event.data['query'])?['type'] as String?,
  _ => null,
};
