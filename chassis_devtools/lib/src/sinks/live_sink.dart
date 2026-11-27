import 'dart:async';
import 'dart:collection';

import 'package:chassis_trace/chassis_trace.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// Connection state of a [LiveSink], for an optional status callback.
enum LiveSinkStatus { connecting, connected, disconnected }

/// Streams the session to the chassis viewer over a WebSocket, as NDJSON
/// text frames (header line first, then one event per frame).
///
/// The app is the client: it connects to the viewer server started by
/// `dart run chassis_devtools:viewer` (default `ws://127.0.0.1:9137/ws/app`)
/// — a Flutter web app cannot host a server, and device → desktop is the
/// standard direction. While the viewer is unreachable, events are buffered
/// (bounded) and the sink retries every [reconnectDelay]; on reconnection
/// it resends the header (the server resumes the session by id and ignores
/// events it already has) and drains the buffer.
///
/// Wire it in debug builds only:
///
/// ```dart
/// TelemetryRecorder(
///   sinks: [if (kDebugMode) LiveSink.localhost()],
///   app: 'evolveme',
/// );
/// ```
///
/// On a physical Android device, `127.0.0.1` is the device: the viewer CLI
/// runs `adb reverse tcp:9137 tcp:9137` on connected devices at startup so
/// [LiveSink.localhost] works unchanged (or run it yourself). On an Android
/// emulator the host machine is `10.0.2.2`:
/// `LiveSink(Uri.parse('ws://10.0.2.2:9137/ws/app'))`. Otherwise, start the
/// viewer with `--host 0.0.0.0` and use the machine's LAN address.
class LiveSink implements TelemetrySink {
  LiveSink(
    this.uri, {
    this.reconnectDelay = const Duration(seconds: 2),
    this.maxBuffered = 20000,
    this.onStatus,
  });

  /// The viewer served on this machine, on [port] (the CLI default is 9137).
  LiveSink.localhost({
    int port = defaultPort,
    void Function(LiveSinkStatus)? onStatus,
  }) : this(Uri.parse('ws://127.0.0.1:$port/ws/app'), onStatus: onStatus);

  /// The default port of `dart run chassis_devtools:viewer`.
  static const int defaultPort = 9137;

  /// The viewer's app endpoint (`ws://host:port/ws/app`).
  final Uri uri;

  /// Delay between reconnection attempts while the viewer is unreachable.
  final Duration reconnectDelay;

  /// Maximum number of lines buffered while disconnected; the oldest are
  /// dropped beyond it ([dropped] counts them).
  final int maxBuffered;

  /// Observes connection state changes (for a debug banner, a log line).
  final void Function(LiveSinkStatus status)? onStatus;

  TraceHeader? _header;
  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _subscription;
  Timer? _reconnectTimer;
  bool _connected = false;
  bool _closed = false;
  final ListQueue<String> _buffer = ListQueue<String>();
  int _dropped = 0;

  /// Whether the socket is currently open.
  bool get isConnected => _connected;

  /// Lines dropped from the disconnected buffer so far.
  int get dropped => _dropped;

  @override
  void start(TraceHeader header) {
    _header = header;
    _connect();
  }

  @override
  void add(TraceEvent event) {
    if (_closed) return;
    final line = TraceCodec.encodeEventLine(event);
    if (_connected) {
      _channel!.sink.add(line);
    } else {
      _enqueue(line);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _subscription?.cancel();
    _subscription = null;
    final channel = _channel;
    _channel = null;
    _connected = false;
    if (channel != null) {
      try {
        await channel.sink.close();
      } catch (_) {
        // The socket may already be gone; closing is best effort.
      }
    }
  }

  void _enqueue(String line) {
    if (_buffer.length >= maxBuffered) {
      _buffer.removeFirst();
      _dropped++;
    }
    _buffer.addLast(line);
  }

  void _connect() {
    if (_closed || _channel != null) return;
    onStatus?.call(LiveSinkStatus.connecting);
    final WebSocketChannel channel;
    try {
      channel = WebSocketChannel.connect(uri);
    } catch (_) {
      _scheduleReconnect();
      return;
    }
    _channel = channel;
    channel.ready.then(
      (_) {
        if (!identical(_channel, channel)) return;
        _onConnected();
      },
      onError: (Object _) {
        if (!identical(_channel, channel)) return;
        _onDisconnected();
      },
    );
    _subscription = channel.stream.listen(
      (_) {}, // the server never talks back on this endpoint
      onDone: () {
        if (!identical(_channel, channel)) return;
        _onDisconnected();
      },
      onError: (Object _) {
        if (!identical(_channel, channel)) return;
        _onDisconnected();
      },
      cancelOnError: true,
    );
  }

  void _onConnected() {
    final header = _header;
    final channel = _channel;
    if (header == null || channel == null) return;
    _connected = true;
    onStatus?.call(LiveSinkStatus.connected);
    channel.sink.add(TraceCodec.encodeHeaderLine(header));
    while (_buffer.isNotEmpty) {
      channel.sink.add(_buffer.removeFirst());
    }
  }

  void _onDisconnected() {
    final wasConnected = _connected;
    _connected = false;
    _subscription?.cancel();
    _subscription = null;
    _channel = null;
    if (wasConnected || _reconnectTimer == null) {
      onStatus?.call(LiveSinkStatus.disconnected);
    }
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_closed || _reconnectTimer != null) return;
    _reconnectTimer = Timer(reconnectDelay, () {
      _reconnectTimer = null;
      _connect();
    });
  }
}
