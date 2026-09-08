// The app's telemetry is readable: states and events carry their fields
// (through the hand-written `toJson()`s), so the viewer and
// `dart run chassis_devtools:query` show `TodoState.todos` instead of
// `Instance of 'TodoState'`. Recorded through the real mediator into a
// MemorySink, then read with the query layer the CLI uses.
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:todo_app/infrastructure/in_memory_todo_repository.dart';
import 'package:todo_app/mediator.dart';
import 'package:todo_app/presentation/todo_screen.dart';

void main() {
  late InMemoryTodoRepository repository;
  late MemorySink sink;
  late TelemetryRecorder recorder;

  setUp(() {
    repository = InMemoryTodoRepository();
    sink = MemorySink();
    recorder = TelemetryRecorder(sinks: [sink], app: 'todo', sessionId: 't');
    Chassis.initialize(
      AppMediator(todoRepository: repository),
      telemetry: recorder,
    );
  });

  tearDown(() async {
    await recorder.close();
    Chassis.reset();
    repository.dispose();
  });

  testWidgets('states, params, and events are recorded with their fields', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: TodoScreen()));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'Buy milk');
    await tester.tap(find.text('Add'));
    await tester.pump();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    final model = SessionModel.build(sink.trace!);

    // The state, as `query state TodoViewModel --diff` renders it.
    final state = stateOf(
      model,
      VmSelector.parse('TodoViewModel'),
      withDiff: true,
    )!;
    final todos = (state.snapshot!.value as Map)['todos'] as Map;
    expect(todos[r'$type'], 'AsyncData<List<Todo>>');
    final todo = (todos['value'] as List).single as Map;
    expect(todo, {
      r'$type': 'Todo',
      'id': '0',
      'title': 'Buy milk',
      'isCompleted': true,
    });
    expect(state.diff!.changes.keys, ['todos.value.0.isCompleted']);
    expect(
      renderState(state),
      contains("~ todos.value.0.isCompleted: false → true"),
    );

    // The flows: the watch, the add, the toggle — with their params.
    final overview = overviewOf(model);
    expect(overview.messages.map((m) => m.messageType), [
      'AddTodoCommand',
      'ToggleTodoCommand',
      'WatchTodosQuery',
    ]);
    final toggle = model.flows.values.firstWhere(
      (f) => f.messageType == 'ToggleTodoCommand',
    );
    expect(toggle.params, {'id': '0'});
    expect(toggle.handler, 'ToggleTodoHandler');
    expect(toggle.status, FlowStatus.done);

    // The one-time event, readable too.
    final sent = model.tracks.values.single.sentEvents.single;
    expect(sent.data['eventType'], 'TodoAdded');
    expect(sent.data['event'], {r'$type': 'TodoAdded'});
    expect(model.errors, isEmpty);
  });
}
