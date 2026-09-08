// Fixtures for `chassis_message_naming`.
//
// Concrete messages follow [Verb][Resource]Command, [Get/Find][Resource]Query
// and Watch[Resource]Query. Abstract intermediates are exempt.

import 'package:chassis/chassis.dart';

// BAD: a Command without the Command suffix.
// expect_lint: chassis_message_naming
final class SaveDraft() extends Command<void>;

// BAD: a ReadQuery without the Query suffix.
// expect_lint: chassis_message_naming
final class FetchTodos() extends ReadQuery<List<String>>;

// BAD: a WatchQuery that does not match Watch[Resource]Query.
// expect_lint: chassis_message_naming
final class TodosStreamQuery() extends WatchQuery<List<String>>;

// GOOD: the shared fixtures in messages.dart follow all three patterns.
