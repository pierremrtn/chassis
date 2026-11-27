import 'dart:convert';

import 'package:chassis_trace/chassis_trace.dart';
import 'package:test/test.dart';

void main() {
  final header = TraceHeader(
    id: 's1',
    startedAt: DateTime.utc(2026, 8, 23, 12),
    app: 'evolveme',
    environment: 'preprod',
    device: 'Pixel 8 Pro',
    platform: 'android',
    debug: true,
    recorder: 'chassis_telemetry 0.1.0',
    labels: const {'build': '412'},
    staticMap: const {
      'format': 'chassis-map',
      'version': 1,
      'package': 'evolveme',
      'nodes': [],
      'edges': [],
    },
    handlers: const [
      TraceHandler(
        message: 'LogMealCommand',
        handler: 'LogMealHandler',
        kind: 'command',
      ),
    ],
  );
  final events = [
    const TraceEvent(
      seq: 1,
      t: 0,
      kind: TraceEventKind.viewModelCreated,
      vm: VmRef(type: 'JournalViewModel', id: 1),
      data: {
        'stateType': 'JournalState',
        'state': {r'$type': 'JournalState', 'entries': <Object?>[]},
      },
    ),
    const TraceEvent(
      seq: 2,
      t: 4198000,
      kind: TraceEventKind.dispatchRequested,
      vm: VmRef(type: 'JournalViewModel', id: 1),
      dispatchId: 41,
      data: {
        'message': {
          'type': 'LogMealCommand',
          'params': {'name': 'Greek yogurt'},
        },
        'messageKind': 'command',
        'key': 'LogMealCommand',
        'policy': {'type': 'concurrent'},
        'optimistic': false,
      },
    ),
    const TraceEvent(
      seq: 3,
      t: 4430000,
      kind: TraceEventKind.resultReceived,
      vm: VmRef(type: 'JournalViewModel', id: 1),
      dispatchId: 41,
      data: {
        'result': {r'$type': 'AsyncData<Meal>', 'value': null},
        'invalidation': 'none',
        'wasOptimistic': false,
      },
    ),
    const TraceEvent(
      seq: 4,
      t: 5000000,
      kind: TraceEventKind.custom,
      data: {'name': 'session.expired', 'data': <String, Object?>{}},
    ),
  ];
  final trace = Trace(header: header, events: events);

  group('JSON document', () {
    test('round-trips through encode/decode', () {
      final json = TraceCodec.encodeJson(trace);
      final decoded = TraceCodec.decode(json);
      expect(decoded.toJson(), trace.toJson());
      expect(decoded.header.handlers, header.handlers);
      expect(decoded.header.labels, {'build': '412'});
      expect(decoded.events.map((e) => e.toString()), [
        'TraceEvent#1 viewModelCreated JournalViewModel#1 t=0µs',
        'TraceEvent#2 dispatchRequested #41 JournalViewModel#1 t=4198000µs',
        'TraceEvent#3 resultReceived #41 JournalViewModel#1 t=4430000µs',
        'TraceEvent#4 custom t=5000000µs',
      ]);
    });

    test('pretty form decodes too', () {
      final json = TraceCodec.encodeJson(trace, pretty: true);
      expect(json, startsWith('{\n'));
      expect(TraceCodec.decode(json).events, hasLength(4));
    });

    test('the envelope is flat on the wire', () {
      final json = jsonDecode(TraceCodec.encodeJson(trace)) as Map;
      expect(json['format'], 'chassis-trace');
      expect(json['version'], 1);
      final second = (json['events'] as List)[1] as Map;
      expect(second.keys, [
        'seq',
        't',
        'kind',
        'dispatchId',
        'vm',
        'message',
        'messageKind',
        'key',
        'policy',
        'optimistic',
      ]);
      expect((json['session'] as Map)['startedAt'], '2026-08-23T12:00:00.000Z');
    });

    test('rejects foreign documents and newer versions', () {
      expect(
        () => TraceCodec.decode('{"format":"other","version":1}'),
        throwsFormatException,
      );
      expect(
        () => TraceCodec.decode('{"format":"chassis-trace","version":2}'),
        throwsFormatException,
      );
      expect(() => TraceCodec.decode('   '), throwsFormatException);
      expect(
        () => TraceCodec.decode(
          '{"format":"chassis-trace","version":1,'
          '"session":{"id":"x","startedAt":"2026-01-01T00:00:00Z"},'
          '"events":[{"seq":1,"t":0,"kind":"teleported"}]}',
        ),
        throwsFormatException,
      );
    });
  });

  group('NDJSON', () {
    test('header line then one event per line decodes to the same trace', () {
      final lines = [
        TraceCodec.encodeHeaderLine(header),
        for (final e in events) TraceCodec.encodeEventLine(e),
        '', // trailing blank line tolerated
      ].join('\n');
      final decoded = TraceCodec.decode(lines);
      expect(decoded.toJson(), trace.toJson());
    });

    test('a header line alone is a trace without events', () {
      final decoded = TraceCodec.decode(TraceCodec.encodeHeaderLine(header));
      expect(decoded.header.id, 's1');
      expect(decoded.events, isEmpty);
    });

    test('event lines without a header are rejected', () {
      expect(
        () => TraceCodec.decode(
          '${TraceCodec.encodeEventLine(events[0])}\n'
          '${TraceCodec.encodeEventLine(events[1])}',
        ),
        throwsFormatException,
      );
    });

    test('a repeated header line (resumed stream) is skipped', () {
      final lines = [
        TraceCodec.encodeHeaderLine(header),
        TraceCodec.encodeEventLine(events[0]),
        TraceCodec.encodeHeaderLine(header), // the app reconnected
        TraceCodec.encodeEventLine(events[1]),
      ].join('\n');
      final decoded = TraceCodec.decode(lines);
      expect(decoded.header.id, 's1');
      expect([for (final e in decoded.events) e.seq], [1, 2]);
    });

    test('a malformed event line is a FormatException naming the line', () {
      final lines = [
        TraceCodec.encodeHeaderLine(header),
        TraceCodec.encodeEventLine(events[0]),
        '{"t":1,"kind":"custom"}', // no seq
      ].join('\n');
      expect(
        () => TraceCodec.decode(lines),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('line 3'),
          ),
        ),
      );
    });
  });

  group('MemorySink', () {
    test('keeps the most recent events and counts the dropped ones', () {
      final sink = MemorySink(capacity: 2);
      expect(sink.trace, isNull);
      sink.start(header);
      for (final e in events) {
        sink.add(e);
      }
      expect(sink.events.map((e) => e.seq), [3, 4]);
      expect(sink.dropped, 2);
      expect(sink.trace!.header.id, 's1');
      expect(sink.trace!.events, hasLength(2));
      sink.clear();
      expect(sink.events, isEmpty);
      expect(sink.dropped, 0);
      expect(sink.header, isNotNull);
    });

    test('ignores events after close', () async {
      final sink = MemorySink();
      sink.start(header);
      await sink.close();
      sink.add(events.first);
      expect(sink.events, isEmpty);
    });
  });
}
