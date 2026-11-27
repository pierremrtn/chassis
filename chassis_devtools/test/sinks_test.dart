import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_devtools/src/sinks/ndjson_writer.dart';
import 'package:chassis_trace/chassis_trace.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

final header = TraceHeader(
  id: 'sess-1',
  startedAt: DateTime.utc(2026, 8, 23, 12),
  app: 'evolveme',
);

TraceEvent event(int seq) => TraceEvent(
  seq: seq,
  t: seq * 1000,
  kind: TraceEventKind.custom,
  data: {'name': 'e$seq', 'data': <String, Object?>{}},
);

/// A minimal app-endpoint server: collects every text frame it receives.
class FakeViewerServer {
  FakeViewerServer._(this._server);

  final HttpServer _server;
  final List<String> frames = [];
  final List<WebSocket> sockets = [];
  final StreamController<String> _incoming = StreamController.broadcast();

  Stream<String> get incoming => _incoming.stream;

  static Future<FakeViewerServer> start() async {
    final http = await HttpServer.bind('127.0.0.1', 0);
    final server = FakeViewerServer._(http);
    http.listen((request) async {
      final socket = await WebSocketTransformer.upgrade(request);
      server.sockets.add(socket);
      socket.listen((data) {
        server.frames.add(data as String);
        server._incoming.add(data);
      });
    });
    return server;
  }

  int get port => _server.port;

  Uri get uri => Uri.parse('ws://127.0.0.1:$port/ws/app');

  Future<void> close() async {
    for (final s in sockets) {
      await s.close();
    }
    await _server.close(force: true);
  }
}

void main() {
  group('NdjsonWriter', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('chassis_ndjson'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('appends queued lines in batches, creating parent dirs', () async {
      final file = File(p.join(tmp.path, 'nested', 'out.ndjson'));
      final writer = NdjsonWriter(
        file: file,
        latency: const Duration(milliseconds: 10),
      );
      writer.writeLine('a');
      writer.writeLine('b');
      expect(file.existsSync(), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(file.readAsStringSync(), 'a\nb\n');
      writer.writeLine('c');
      await writer.close();
      expect(file.readAsStringSync(), 'a\nb\nc\n');
      writer.writeLine('ignored after close');
      await writer.flush();
      expect(file.readAsStringSync(), 'a\nb\nc\n');
    });
  });

  group('TraceFileSink', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('chassis_sink'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('writes a decodable NDJSON trace', () async {
      final path = p.join(tmp.path, 's.chassis-trace.ndjson');
      final sink = TraceFileSink.path(path);
      sink.start(header);
      sink.add(event(1));
      sink.add(event(2));
      await sink.close();
      final trace = TraceCodec.decode(File(path).readAsStringSync());
      expect(trace.header.id, 'sess-1');
      expect(trace.events.map((e) => e.seq), [1, 2]);
      expect(sink.file.path, path);
    });
  });

  group('LiveSink', () {
    test(
      'sends the header then events, as one NDJSON line per frame',
      () async {
        final server = await FakeViewerServer.start();
        addTearDown(server.close);
        final statuses = <LiveSinkStatus>[];
        final sink = LiveSink(server.uri, onStatus: statuses.add);
        sink.start(header);
        sink.add(event(1));
        sink.add(event(2));
        await server.incoming.take(3).toList();
        expect(server.frames, hasLength(3));
        final first = jsonDecode(server.frames[0]) as Map;
        expect(first['format'], 'chassis-trace');
        expect((first['session'] as Map)['id'], 'sess-1');
        expect((jsonDecode(server.frames[1]) as Map)['seq'], 1);
        expect((jsonDecode(server.frames[2]) as Map)['seq'], 2);
        expect(sink.isConnected, isTrue);
        expect(statuses, [LiveSinkStatus.connecting, LiveSinkStatus.connected]);
        await sink.close();
      },
    );

    test('buffers while the viewer is down and drains on connection', () async {
      // Reserve a port, then release it so nothing listens there yet.
      final probe = await ServerSocket.bind('127.0.0.1', 0);
      final port = probe.port;
      await probe.close();

      final sink = LiveSink(
        Uri.parse('ws://127.0.0.1:$port/ws/app'),
        reconnectDelay: const Duration(milliseconds: 50),
        maxBuffered: 3,
      );
      sink.start(header);
      for (var i = 1; i <= 5; i++) {
        sink.add(event(i));
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(sink.isConnected, isFalse);
      expect(sink.dropped, 2);

      // Now bring the server up on that port.
      final http = await HttpServer.bind('127.0.0.1', port);
      final frames = <String>[];
      final got = Completer<void>();
      http.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((data) {
          frames.add(data as String);
          if (frames.length == 4) got.complete();
        });
      });
      await got.future.timeout(const Duration(seconds: 5));
      expect((jsonDecode(frames[0]) as Map)['format'], 'chassis-trace');
      expect(
        [for (final f in frames.skip(1)) (jsonDecode(f) as Map)['seq']],
        [3, 4, 5],
      );
      await sink.close();
      await http.close(force: true);
    });

    test(
      'reconnects after the viewer goes away and resends the header',
      () async {
        final server = await FakeViewerServer.start();
        final sink = LiveSink(
          server.uri,
          reconnectDelay: const Duration(milliseconds: 50),
        );
        sink.start(header);
        sink.add(event(1));
        await server.incoming.take(2).toList();
        // Kill the server, keep the port.
        final port = server.port;
        await server.close();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        sink.add(event(2)); // buffered
        final http = await HttpServer.bind('127.0.0.1', port);
        final frames = <String>[];
        final got = Completer<void>();
        http.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen((data) {
            frames.add(data as String);
            if (frames.length == 2) got.complete();
          });
        });
        await got.future.timeout(const Duration(seconds: 5));
        expect((jsonDecode(frames[0]) as Map)['format'], 'chassis-trace');
        expect((jsonDecode(frames[1]) as Map)['seq'], 2);
        await sink.close();
        await http.close(force: true);
      },
    );

    test('close stops reconnecting', () async {
      final sink = LiveSink(
        Uri.parse('ws://127.0.0.1:1/ws/app'),
        reconnectDelay: const Duration(milliseconds: 10),
      );
      sink.start(header);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await sink.close();
      sink.add(event(1));
      expect(sink.isConnected, isFalse);
    });
  });
}
