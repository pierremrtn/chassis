// Fixtures for `chassis_message_shape`.
//
// Concrete messages are final classes with final fields. Abstract and
// sealed intermediates are exempt.

import 'package:chassis/chassis.dart';

// BAD: a concrete message left subclassable.
// expect_lint: chassis_message_shape
base class RefreshCacheCommand() extends Command<void>;

// BAD: a mutable field on a message.
final class UpdateTitleCommand extends Command<void> {
  UpdateTitleCommand(this.title);

  // expect_lint: chassis_message_shape
  String title;

  @override
  Map<String, Object?> get params => {'title': title};
}

// GOOD: abstract intermediates may stay open.
abstract base class TodoScopedCommand extends Command<void> {}

// GOOD: final + immutable (see also messages.dart).
final class ArchiveTodoCommand(final String id) extends Command<void> {
  @override
  Map<String, Object?> get params => {'id': id};
}
