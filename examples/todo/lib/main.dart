import 'package:chassis_devtools/chassis_devtools.dart';
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'package:todo_app/infrastructure/in_memory_todo_repository.dart';
import 'package:todo_app/chassis_map.g.dart';
import 'package:todo_app/mediator.dart';
import 'package:todo_app/presentation/todo_screen.dart';

void main() {
  // Telemetry records every ViewModel, dispatch, and state change as a
  // trace. In debug builds the LiveSink streams it to the chassis viewer
  // (`dart run chassis_devtools:viewer`); the MemorySink keeps the last
  // events in memory either way.
  final telemetry = TelemetryRecorder(
    sinks: [MemorySink(), if (kDebugMode) LiveSink.localhost()],
    staticMap: kDebugMode ? chassisMap : null,
    app: 'todo',
    environment: kDebugMode ? 'debug' : 'release',
  );

  // The generated constructor is the dependency manifest: it requires
  // exactly the repositories the handlers need.
  Chassis.initialize(
    AppMediator(todoRepository: InMemoryTodoRepository())
      // Traces every dispatch with its params, outcome, and duration.
      ..addMiddleware(LoggingMiddleware()),
    telemetry: telemetry,
  );

  runApp(const MaterialApp(title: 'Todo List', home: TodoScreen()));
}
