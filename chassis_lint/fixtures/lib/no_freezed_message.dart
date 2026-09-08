// Fixtures for `chassis_no_freezed_message`.
//
// Commands and Queries are plain final classes; freezed belongs to states
// and events.

import 'package:chassis/chassis.dart';
import 'package:freezed_annotation/freezed_annotation.dart';

// BAD: a freezed message.
// expect_lint: chassis_no_freezed_message
@freezed
final class DeleteTodoCommand() extends Command<void>;

// GOOD: freezed on a state class is none of this rule's business.
@freezed
class TodoListState {
  const TodoListState();
}
