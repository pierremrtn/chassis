import 'package:chassis_telemetry/src/query/describe.dart';
import 'package:chassis_telemetry/src/query/diff.dart';
import 'package:chassis_telemetry/src/query/session_model.dart';
import 'package:chassis_telemetry/src/query/value.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';

// The projections an agent (or a human at the terminal) asks for, each a
// compact answer to one question: what happened in this session, which
// events since this cursor, the chain of this dispatch, the state of this
// ViewModel at this instant, the errors. They are pure functions over a
// `SessionModel`; the server and the CLI render them as JSON or text.

// ── ViewModel selection ──────────────────────────────────────────────────

/// Names a ViewModel type, optionally one instance of it: `TodoViewModel`
/// or `TodoViewModel#2`.
class const VmSelector({required final String type, final int? id}) {
  /// Parses `Type` or `Type#id`. Throws a [FormatException] on a malformed
  /// instance number.
  factory VmSelector.parse(String text) {
    final hash = text.indexOf('#');
    if (hash == -1) return VmSelector(type: text.trim());
    final id = int.tryParse(text.substring(hash + 1).trim());
    if (id == null) {
      throw FormatException('Expected Type or Type#id, got "$text"');
    }
    return VmSelector(type: text.substring(0, hash).trim(), id: id);
  }

  /// Whether [vm] is selected.
  bool matches(VmRef vm) => vm.type == type && (id == null || vm.id == id);

  @override
  String toString() => id == null ? type : '$type#$id';
}

/// The instance of [selector] that exists at [atSeq] (default: the end of
/// the session): the most recently created instance that was not disposed
/// before that point; failing that, the most recently created instance
/// of the type. Null when the type never appeared.
Track? resolveTrack(SessionModel model, VmSelector selector, {int? atSeq}) {
  final candidates = [
    for (final track in model.tracksInOrder)
      if (selector.matches(track.vm)) track,
  ];
  if (candidates.isEmpty) return null;
  if (selector.id != null) return candidates.last;
  final seq = atSeq ?? model.lastSeq;
  Track? best;
  for (final track in candidates) {
    final created = track.events.isEmpty ? 0 : track.events.first.seq;
    if (created > seq) continue;
    final disposedBefore =
        track.disposedAt != null && _seqOfDisposal(track) < seq;
    if (disposedBefore) continue;
    best = track;
  }
  return best ?? candidates.last;
}

int _seqOfDisposal(Track track) {
  for (final event in track.events.reversed) {
    if (event.kind == TraceEventKind.viewModelDisposed) return event.seq;
  }
  return 1 << 62;
}

// ── Overview ─────────────────────────────────────────────────────────────

/// One ViewModel instance in the overview.
class const VmOverview({
  required final VmRef vm,
  required final bool alive,
  required final int? createdAt,
  required final int? disposedAt,
  required final int stateChanges,
  required final TrackStats stats,
}) {
  Map<String, Object?> toJson() => {
    'vm': vm.toJson(),
    'alive': alive,
    if (createdAt != null) 'createdAt': createdAt,
    if (disposedAt != null) 'disposedAt': disposedAt,
    'stateChanges': stateChanges,
    ...stats.toJson(),
  };
}

/// One message type in the overview: how often it was dispatched and how
/// it went.
class MessageOverview({
  required final String messageType,
  required final FlowKind kind,
  final String? handler,
}) {
  int flows = 0;
  int errors = 0;
  int inflight = 0;
  int dropped = 0;
  int debounced = 0;
  int queued = 0;
  int superseded = 0;
  final List<int> durations = [];

  /// The median duration of the completed runs/reads (or watches), in
  /// microseconds.
  double? get medianDurationUs => median(durations);

  Map<String, Object?> toJson() => {
    'messageType': messageType,
    'kind': kind.name,
    if (handler != null) 'handler': handler,
    'flows': flows,
    'errors': errors,
    'inflight': inflight,
    'dropped': dropped,
    'debounced': debounced,
    'queued': queued,
    'superseded': superseded,
    'medianDurationUs': medianDurationUs,
  };
}

/// The digest of a session: who, how long, which ViewModels, which
/// messages and how they went, policy outcomes, errors.
class const SessionOverview({
  required final TraceHeader header,
  required final int eventCount,
  required final int lastSeq,

  /// `t` of the last event — the recorded span, in microseconds.
  required final int endT,
  required final List<VmOverview> viewModels,
  required final List<MessageOverview> messages,

  /// `policyOutcome` decisions → count.
  required final Map<String, int> policyOutcomes,

  /// Failed results and emissions, plus the uncaught errors.
  required final int errorCount,

  /// The `uncaughtError` events among [errorCount].
  required final int uncaughtErrorCount,
  required final int customEvents,

  /// Flows still open (in flight, requested, or active watches).
  required final int openFlows,
}) {
  int get aliveViewModels => viewModels.where((v) => v.alive).length;

  Map<String, Object?> toJson() => {
    'session': header.toJson(),
    'eventCount': eventCount,
    'lastSeq': lastSeq,
    'endT': endT,
    'viewModels': [for (final v in viewModels) v.toJson()],
    'messages': [for (final m in messages) m.toJson()],
    'policyOutcomes': policyOutcomes,
    'errorCount': errorCount,
    'uncaughtErrorCount': uncaughtErrorCount,
    'customEvents': customEvents,
    'openFlows': openFlows,
  };
}

/// Computes the overview of [model].
SessionOverview overviewOf(SessionModel model) {
  final messages = <String, MessageOverview>{};
  final policyOutcomes = <String, int>{};
  var openFlows = 0;
  for (final flow in model.flows.values) {
    final m = messages.putIfAbsent(
      flow.messageType,
      () => MessageOverview(
        messageType: flow.messageType,
        kind: flow.kind,
        handler: flow.handler ?? model.handlers[flow.messageType]?.handler,
      ),
    );
    m.flows++;
    if (flow.error) m.errors++;
    if (flow.status.open) {
      openFlows++;
      if (flow.status == FlowStatus.inflight) m.inflight++;
    }
    if (flow.decision != null) {
      policyOutcomes[flow.decision!] =
          (policyOutcomes[flow.decision!] ?? 0) + 1;
    }
    switch (flow.decision) {
      case 'dropped':
        m.dropped++;
      case 'debounced':
        m.debounced++;
      case 'queued':
        m.queued++;
    }
    if (flow.invalidation == 'superseded') m.superseded++;
    if (flow.durationUs != null) m.durations.add(flow.durationUs!);
  }
  final sortedMessages = messages.values.toList()
    ..sort((a, b) => a.messageType.compareTo(b.messageType));
  return SessionOverview(
    header: model.header,
    eventCount: model.events.length,
    lastSeq: model.lastSeq,
    endT: model.endT,
    viewModels: [
      for (final track in model.tracksInOrder)
        VmOverview(
          vm: track.vm,
          alive: track.alive,
          createdAt: track.createdAt,
          disposedAt: track.disposedAt,
          stateChanges: track.states.length,
          stats: track.stats,
        ),
    ],
    messages: sortedMessages,
    policyOutcomes: policyOutcomes,
    errorCount: model.errors.length,
    uncaughtErrorCount: model.errors
        .where((e) => e.kind == TraceEventKind.uncaughtError)
        .length,
    customEvents: model.events
        .where((e) => e.kind == TraceEventKind.custom)
        .length,
    openFlows: openFlows,
  );
}

// ── Events ───────────────────────────────────────────────────────────────

/// A page of events matching a filter, oldest first.
class const EventPage({
  required final List<TraceEvent> events,

  /// Whether more events matched beyond [events] (the page was capped).
  required final bool hasMore,

  /// The `seq` to continue from: that of the last event returned, or the
  /// `afterSeq` the query started from when nothing matched.
  required final int nextAfterSeq,
}) {
  Map<String, Object?> toJson() => {
    'events': [for (final e in events) e.toJson()],
    'hasMore': hasMore,
    'nextAfterSeq': nextAfterSeq,
  };
}

/// Filters the session's events.
///
/// - [afterSeq]: only events with `seq > afterSeq` (the cursor);
/// - [kinds]: only these kinds;
/// - [vm]: only events of this ViewModel (their own `vm`, or their flow's);
/// - [dispatchId]: only events of this flow;
/// - [fromT] / [toT]: only events with `fromT ≤ t ≤ toT`;
/// - [limit]: at most this many events (then [EventPage.hasMore]).
EventPage eventsWhere(
  SessionModel model, {
  int afterSeq = 0,
  Set<TraceEventKind>? kinds,
  VmSelector? vm,
  int? dispatchId,
  int? fromT,
  int? toT,
  int? limit,
}) {
  final out = <TraceEvent>[];
  var hasMore = false;
  for (final event in model.events) {
    if (event.seq <= afterSeq) continue;
    if (fromT != null && event.t < fromT) continue;
    if (toT != null && event.t > toT) break;
    if (kinds != null && !kinds.contains(event.kind)) continue;
    if (dispatchId != null && event.dispatchId != dispatchId) continue;
    if (vm != null) {
      final owner = event.vm ?? model.flowOf(event)?.vm;
      if (owner == null || !vm.matches(owner)) continue;
    }
    if (limit != null && out.length >= limit) {
      hasMore = true;
      break;
    }
    out.add(event);
  }
  return EventPage(
    events: out,
    hasMore: hasMore,
    nextAfterSeq: out.isEmpty ? afterSeq : out.last.seq,
  );
}

// ── Dispatch chain ───────────────────────────────────────────────────────

/// One step of a chain: the event, its label, and the time since the
/// previous step.
class const ChainStep({
  required final TraceEvent event,
  required final ChainLabel label,

  /// Microseconds since the previous step (null for the first).
  required final int? deltaUs,
}) {
  Map<String, Object?> toJson() => {
    'seq': event.seq,
    't': event.t,
    'kind': event.kind.name,
    'title': label.title,
    'detail': label.detail,
    if (deltaUs != null) 'deltaUs': deltaUs,
  };
}

/// The causal chain of one flow: its steps in order, and the effects it
/// caused on its ViewModel.
///
/// **Attribution of effects.** The trace records both the framework's
/// report (`resultReceived`, `watchEmission`, `policyOutcome`) and what the
/// ViewModel's callback did next (`stateChanged`, `eventSent`); nothing
/// links the two explicitly. The rule, the same the viewer applies by
/// reading the track in order: a `stateChanged` or `eventSent` is caused
/// by the flow of the most recent flow event on the same ViewModel. It
/// holds because a ViewModel is single-threaded — the callback runs right
/// after the report — and it is a heuristic: two flows of the same
/// ViewModel completing back to back can hand an effect to the wrong one.
class const DispatchChain({
  required final Flow flow,
  required final List<ChainStep> steps,

  /// `stateChanged` / `eventSent` events attributed to the flow.
  required final List<TraceEvent> effects,
}) {
  /// From the first step to the last.
  int get totalUs =>
      steps.isEmpty ? 0 : steps.last.event.t - steps.first.event.t;

  Map<String, Object?> toJson() => {
    'flow': flow.toJson(),
    'steps': [for (final s in steps) s.toJson()],
    'effects': [for (final e in effects) e.toJson()],
    'totalUs': totalUs,
    'stillRunning': flow.status.open,
  };
}

/// The chain of flow [dispatchId], or null when the session has no such
/// flow.
DispatchChain? chainOf(SessionModel model, int dispatchId) {
  final flow = model.flows[dispatchId];
  if (flow == null) return null;
  final steps = <ChainStep>[];
  for (var i = 0; i < flow.events.length; i++) {
    final event = flow.events[i];
    steps.add(
      ChainStep(
        event: event,
        label: chainLabel(model, event),
        deltaUs: i == 0 ? null : event.t - flow.events[i - 1].t,
      ),
    );
  }
  final effects = <TraceEvent>[];
  final track = model.trackOf(flow.vm);
  if (track != null) {
    int? current;
    for (final event in track.events) {
      if (event.dispatchId != null) {
        current = event.dispatchId;
        continue;
      }
      if (current != dispatchId) continue;
      if (event.kind == TraceEventKind.stateChanged ||
          event.kind == TraceEventKind.eventSent) {
        effects.add(event);
      }
    }
  }
  return DispatchChain(flow: flow, steps: steps, effects: effects);
}

// ── ViewModel state ──────────────────────────────────────────────────────

/// The state of a ViewModel instance at an instant, with the previous
/// snapshot and (on request) the diff between the two.
class const VmState({
  required final Track track,

  /// The state in force at the instant, or null when none was recorded
  /// yet.
  required final StateSnapshot? snapshot,
  required final StateSnapshot? previous,
  required final ValueDiff? diff,
}) {
  Map<String, Object?> toJson() => {
    'vm': track.vm.toJson(),
    'alive': track.alive,
    if (snapshot != null) 'state': snapshot!.toJson(),
    if (previous != null) 'previous': previous!.toJson(),
    if (diff != null) 'diff': diff!.toJson(),
  };
}

/// The state of [vm] at [atSeq] or [atT] (default: the end of the
/// session). [vm] without an instance number resolves to the instance
/// alive at that instant ([resolveTrack]). Returns null when the type never
/// appeared.
VmState? stateOf(
  SessionModel model,
  VmSelector vm, {
  int? atSeq,
  int? atT,
  bool withDiff = false,
}) {
  var seq = atSeq;
  if (seq == null && atT != null) {
    // The last event at or before atT.
    for (final event in model.events) {
      if (event.t > atT) break;
      seq = event.seq;
    }
    seq ??= 0;
  }
  final track = resolveTrack(model, vm, atSeq: seq);
  if (track == null) return null;
  final snapshot = seq == null ? track.lastState : track.stateAtSeq(seq);
  StateSnapshot? previous;
  if (snapshot != null) {
    final i = track.states.indexOf(snapshot);
    if (i > 0) previous = track.states[i - 1];
  }
  return VmState(
    track: track,
    snapshot: snapshot,
    previous: previous,
    diff: withDiff && snapshot != null && previous != null
        ? diffValues(previous.value, snapshot.value)
        : null,
  );
}

// ── Errors ───────────────────────────────────────────────────────────────

/// One error of the session: a `resultReceived` / `watchEmission` carrying
/// an `AsyncError` — with its flow and the chain that led to it — or an
/// `uncaughtError`, which has neither ([source] says where it came from).
class const ErrorEntry({
  required final TraceEvent event,
  required final Flow? flow,

  /// The encoded error value.
  required final Object? error,

  /// `Type · message`.
  required final String description,
  required final DispatchChain? chain,

  /// `uncaughtError` only: `framework`, `isolate`, or `manual`.
  final String? source,

  /// `uncaughtError` only: where the framework caught it (`building
  /// TodoList`).
  final String? context,

  /// `uncaughtError` only: whether the error is a bug (an `Error`) rather
  /// than an expected failure.
  final bool? fatal,
}) {
  Map<String, Object?> toJson() => {
    'seq': event.seq,
    't': event.t,
    'kind': event.kind.name,
    if (source != null) 'source': source,
    if (context != null) 'context': context,
    if (fatal != null) 'fatal': fatal,
    if (event.dispatchId != null) 'dispatchId': event.dispatchId,
    if (flow != null) 'vm': flow!.vm.toJson(),
    if (flow != null) 'messageType': flow!.messageType,
    if (flow?.handler != null) 'handler': flow!.handler,
    'description': description,
    'error': error,
    if (chain != null) 'chain': [for (final s in chain!.steps) s.toJson()],
  };
}

/// The errors of the session after [afterSeq], oldest first.
List<ErrorEntry> errorsOf(SessionModel model, {int afterSeq = 0}) => [
  for (final event in model.errors)
    if (event.seq > afterSeq) _errorEntry(model, event),
];

ErrorEntry _errorEntry(SessionModel model, TraceEvent event) {
  final data = event.data;
  if (event.kind == TraceEventKind.uncaughtError) {
    return ErrorEntry(
      event: event,
      flow: null,
      error: data['error'],
      description: describeError(data['error']),
      chain: null,
      source: data['source'] as String?,
      context: data['context'] as String?,
      fatal: data['fatal'] as bool?,
    );
  }
  final value = event.kind == TraceEventKind.resultReceived
      ? data['result']
      : data['state'];
  final error = errorOf(value);
  return ErrorEntry(
    event: event,
    flow: model.flowOf(event),
    error: error,
    description: describeError(error),
    chain: event.dispatchId == null ? null : chainOf(model, event.dispatchId!),
  );
}
