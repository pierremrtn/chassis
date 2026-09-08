// Fixtures for the handler rules: `chassis_handler_naming`,
// `chassis_handler_stateless`, and `chassis_missing_handler_annotation`.

import 'package:chassis/chassis.dart';

import 'messages.dart';

// GOOD: annotated, stateless, named after its message.
@chassisHandler
class SaveTodoCommandHandler
    implements CommandHandler<SaveTodoCommand, String> {
  @override
  Future<String> run(SaveTodoCommand command) async => command.title;
}

// BAD: the name is not derived from the message.
@chassisHandler
// expect_lint: chassis_handler_naming
class TodoSaver implements CommandHandler<SaveTodoCommand, String> {
  @override
  Future<String> run(SaveTodoCommand command) async => command.title;
}

// BAD: mutable state, shared by every dispatch.
@chassisHandler
class LoadTodosQueryHandler
    implements ReadHandler<LoadTodosQuery, List<String>> {
  // expect_lint: chassis_handler_stateless
  int callCount = 0;

  @override
  Future<List<String>> read(LoadTodosQuery query) async {
    callCount++;
    return const [];
  }
}

// BAD: handler-shaped, but invisible to the generator.
// expect_lint: chassis_missing_handler_annotation
class WatchTodosQueryHandler
    implements WatchHandler<WatchTodosQuery, List<String>> {
  @override
  Stream<List<String>> watch(WatchTodosQuery query) => const Stream.empty();
}
