import 'package:chassis_telemetry/src/trace/trace.dart';

/// Destination of a recorder's events. A sink receives the session header
/// once, then every event in [TraceEvent.seq] order, then [close].
///
/// Contract:
/// - [start] is called exactly once, before the first [add] — the recorder
///   emits it lazily, at `Chassis.initialize` or at the first event;
/// - calls are synchronous and must return immediately: buffer and flush on
///   your own schedule (an event loop turn, a timer, a socket's backpressure);
/// - a throwing sink is reported through `FlutterError.reportError` and
///   isolated — it never breaks the app nor the other sinks.
abstract interface class TelemetrySink {
  /// The session begins. [header] carries the metadata every consumer
  /// needs before the first event (including the handler registry when the
  /// recorder was installed through `Chassis.initialize`).
  void start(TraceHeader header);

  /// One event, in sequence order.
  void add(TraceEvent event);

  /// Flushes and releases resources. Events added after [close] are
  /// dropped.
  Future<void> close();
}
