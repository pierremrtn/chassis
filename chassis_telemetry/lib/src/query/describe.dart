import 'package:chassis_telemetry/src/query/diff.dart';
import 'package:chassis_telemetry/src/query/session_model.dart';
import 'package:chassis_telemetry/src/query/value.dart';
import 'package:chassis_telemetry/src/trace/trace.dart';

/// The human description of an event — what the viewer's event table shows
/// on a row, and what the query CLI prints on a line.
///
/// Port of the viewer's `model/describe.ts`: same subject, same detail
/// wording, so a line in the terminal reads like a row on screen.
class const EventDescription({
  /// The viewer's semantic class of the event (`k-command`, `k-read`,
  /// `k-watch`, `k-vm`, `k-policy`, `k-success`, `k-error`, `k-custom`).
  required final String kindClass,

  /// The class the event is about — the message of a flow event, the
  /// state/event type of a ViewModel event, the ViewModel of a lifecycle
  /// event. The first thing to read.
  required final String subject,

  /// What happened to it: outcome, handler, result, field count…
  required final String detail,

  /// The owning ViewModel type (`''` for a custom event).
  required final String owner,

  /// The owning ViewModel instance key (`Type#id`), or null.
  required final String? ownerKey,

  /// The flow id, or null.
  required final int? flowId,

  /// The flow's duration when the event closes it, in microseconds.
  required final int? durationUs,
  required final bool isError,
  required final Flow? flow,
});

/// The semantic class of a flow's kind.
String flowKindClass(Flow? flow) => switch (flow?.kind) {
  null => 'k-custom',
  FlowKind.command => 'k-command',
  FlowKind.read => 'k-read',
  FlowKind.watch => 'k-watch',
};

/// Describes [event] in the context of [model].
EventDescription describeEvent(SessionModel model, TraceEvent event) {
  final flow = model.flowOf(event);
  final vm = event.vm ?? flow?.vm;
  final owner = vm?.type ?? '';
  final ownerKey = vm == null ? null : vmKey(vm);
  final flowId = flow?.id ?? event.dispatchId;
  final data = event.data;
  final message = flow?.messageType ?? '';

  EventDescription build({
    required String kindClass,
    required String subject,
    required String detail,
    int? durationUs,
    bool isError = false,
  }) => EventDescription(
    kindClass: kindClass,
    subject: subject,
    detail: detail,
    owner: owner,
    ownerKey: ownerKey,
    flowId: flowId,
    durationUs: durationUs,
    isError: isError,
    flow: flow,
  );

  switch (event.kind) {
    case TraceEventKind.viewModelCreated:
      return build(
        kindClass: 'k-vm',
        subject: event.vm?.type ?? '',
        detail: 'created · ${data['stateType']}',
      );
    case TraceEventKind.viewModelDisposed:
      return build(
        kindClass: 'k-vm',
        subject: event.vm?.type ?? '',
        detail: 'disposed',
      );
    case TraceEventKind.stateChanged:
      final previous = model.previousState(event);
      final n = previous == null
          ? null
          : changedFields(diffValues(previous.value, data['next'])).length;
      return build(
        kindClass: 'k-vm',
        subject: data['stateType'] as String? ?? '',
        detail: n == null
            ? 'first state'
            : '$n ${n == 1 ? 'field' : 'fields'} changed',
      );
    case TraceEventKind.eventSent:
      return build(
        kindClass: 'k-vm',
        subject: data['eventType'] as String? ?? '',
        detail: data['buffered'] == true ? 'buffered' : 'delivered',
      );
    case TraceEventKind.dispatchRequested:
      final policy = asObject(data['policy']) ?? const {};
      final policyType = policy['type'];
      final debounceMs = policy['debounceMs'];
      final parts = [
        // The default policy (concurrent) goes without saying.
        if (policyType != null && policyType != 'concurrent')
          '$policyType'
              '${debounceMs is num && debounceMs > 0 ? ' $debounceMs ms' : ''}',
        if (data['optimistic'] == true) 'optimistic',
      ];
      return build(
        kindClass: flowKindClass(flow),
        subject: messageTypeOf(event) ?? '',
        detail: parts.join(' · '),
      );
    case TraceEventKind.policyOutcome:
      final winner = data['winnerDispatchId'];
      return build(
        kindClass: 'k-policy',
        subject: message,
        detail:
            '${data['decision']}${winner == null ? '' : ' · winner #$winner'}',
      );
    case TraceEventKind.dispatchSent:
      final handler = data['handler'];
      return build(
        kindClass: flowKindClass(flow),
        subject: messageTypeOf(event) ?? '',
        detail: handler is String ? '→ $handler' : '→ mediator',
      );
    case TraceEventKind.resultReceived:
      final result = data['result'];
      final error = isAsyncError(result);
      final invalidation = data['invalidation'];
      final inv = invalidation != null && invalidation != 'none'
          ? ' · invalidation $invalidation'
          : '';
      final what = error ? describeError(errorOf(result)) : summarize(result);
      return build(
        kindClass: error ? 'k-error' : 'k-success',
        subject: message,
        detail: '${error ? 'AsyncError · $what' : what}$inv',
        durationUs: flow?.durationUs,
        isError: error,
      );
    case TraceEventKind.watchStarted:
      final handler = data['handler'];
      return build(
        kindClass: 'k-watch',
        subject: messageTypeOf(event) ?? '',
        detail: data['replacedPrevious'] == true
            ? 'replaced previous'
            : handler is String
            ? '→ $handler'
            : '',
      );
    case TraceEventKind.watchEmission:
      final state = data['state'];
      final error = isAsyncError(state);
      final String detail;
      if (error) {
        detail = 'AsyncError · ${describeError(errorOf(state))}';
      } else {
        final stripped = summarize(state)
            .replaceFirst(RegExp(r'^AsyncData<[^>]*>>? ?·? ?'), '');
        detail = stripped.isEmpty ? 'emission' : stripped;
      }
      return build(
        kindClass: error ? 'k-error' : 'k-watch',
        subject: message,
        detail: detail,
        isError: error,
      );
    case TraceEventKind.watchEnded:
      return build(
        kindClass: 'k-watch',
        subject: message,
        detail: 'reason ${data['reason']}',
        durationUs: flow?.durationUs,
      );
    case TraceEventKind.custom:
      final keys = (asObject(data['data']) ?? const {}).keys.toList();
      return build(
        kindClass: 'k-custom',
        subject: data['name'] as String? ?? '',
        detail: keys.take(3).join(', '),
      );
    case TraceEventKind.uncaughtError:
      final error = data['error'];
      final message = errorMessage(error);
      final context = data['context'];
      return build(
        kindClass: 'k-error',
        subject: typeOf(error),
        detail: [
          if (message.isNotEmpty) message,
          if (context is String && context.isNotEmpty) context,
        ].join(' · '),
        isError: true,
      );
  }
}

/// A step of a flow's causal chain: a short title and its detail.
class const ChainLabel({
  required final String title,
  required final String detail,
});

/// The label of [event] as a step of its flow's chain (the viewer's
/// inspector wording).
ChainLabel chainLabel(SessionModel model, TraceEvent event) {
  final d = describeEvent(model, event);
  final data = event.data;
  switch (event.kind) {
    case TraceEventKind.dispatchRequested:
      return ChainLabel(
        title: 'dispatchRequested #${event.dispatchId}',
        detail: '${event.vm?.type} · ${messageTypeOf(event)}',
      );
    case TraceEventKind.policyOutcome:
      final decision = data['decision'];
      final why = switch (decision) {
        'immediate' => 'no flow in progress',
        'dropped' =>
          'run #${data['winnerDispatchId']} in flight — takes its result',
        'debounced' => 'joined the ${d.flow?.debounceMs ?? ''} ms window',
        _ => 'queued behind the run in flight',
      };
      return ChainLabel(title: 'policyOutcome $decision', detail: why);
    case TraceEventKind.dispatchSent:
      return ChainLabel(
        title: 'dispatchSent → ${data['handler'] ?? 'mediator'}',
        detail: messageTypeOf(event) ?? '',
      );
    case TraceEventKind.resultReceived:
      return ChainLabel(
        title: 'resultReceived ${typeOf(data['result'])}',
        detail:
            'invalidation ${data['invalidation']}'
            '${data['wasOptimistic'] == true ? ' · optimistic' : ''}',
      );
    case TraceEventKind.watchStarted:
      return ChainLabel(
        title: 'watchStarted #${event.dispatchId}',
        detail: '${event.vm?.type} · ${messageTypeOf(event)}',
      );
    case TraceEventKind.watchEmission:
      return ChainLabel(
        title: 'watchEmission ${typeOf(data['state'])}',
        detail: d.detail,
      );
    case TraceEventKind.watchEnded:
      return ChainLabel(title: 'watchEnded ${data['reason']}', detail: '');
    case TraceEventKind.viewModelDisposed:
      return ChainLabel(
        title: 'viewModelDisposed',
        detail: 'flow closed by disposal',
      );
    case TraceEventKind.viewModelCreated ||
        TraceEventKind.stateChanged ||
        TraceEventKind.eventSent ||
        TraceEventKind.custom ||
        TraceEventKind.uncaughtError:
      return ChainLabel(title: event.kind.name, detail: d.detail);
  }
}

/// The payload an event carries, labelled by its type — for a tree view.
({String label, Object? value})? payloadOf(TraceEvent event) {
  final data = event.data;
  switch (event.kind) {
    case TraceEventKind.viewModelCreated:
      return (label: '${data['stateType']}', value: data['state']);
    case TraceEventKind.stateChanged:
      return (label: '${data['stateType']}', value: data['next']);
    case TraceEventKind.eventSent:
      return (label: '${data['eventType']}', value: data['event']);
    case TraceEventKind.dispatchRequested || TraceEventKind.dispatchSent:
      final message = asObject(data['message']) ?? const {};
      return (
        label: '${message['type']}',
        value: {r'$type': message['type'], ...?asObject(message['params'])},
      );
    case TraceEventKind.resultReceived:
      return (label: typeOf(data['result']), value: data['result']);
    case TraceEventKind.watchStarted:
      final query = asObject(data['query']) ?? const {};
      return (
        label: '${query['type']}',
        value: {r'$type': query['type'], ...?asObject(query['params'])},
      );
    case TraceEventKind.watchEmission:
      return (label: typeOf(data['state']), value: data['state']);
    case TraceEventKind.custom:
      return (
        label: '${data['name']}',
        value: {r'$type': 'data', ...?asObject(data['data'])},
      );
    case TraceEventKind.uncaughtError:
      final coalesced = data['coalesced'];
      return (
        label: typeOf(data['error']),
        value: {
          r'$type': 'uncaughtError',
          'source': data['source'],
          'fatal': data['fatal'],
          if (data['library'] != null) 'library': data['library'],
          if (data['context'] != null) 'context': data['context'],
          if (coalesced is num && coalesced > 0) 'coalesced': coalesced,
          'error': data['error'],
          'stackTrace': data['stackTrace'],
        },
      );
    case TraceEventKind.viewModelDisposed ||
        TraceEventKind.policyOutcome ||
        TraceEventKind.watchEnded:
      return null;
  }
}
