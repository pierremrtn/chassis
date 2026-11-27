// Fixtures for `chassis_message_params`.
//
// `params` is a message's identity (`==`/`hashCode`), its `toString`, and
// what logging and telemetry record. A concrete message with fields
// overrides it, and the override names every field.

import 'package:chassis/chassis.dart';

// BAD: primary-constructor fields and no `params` — every instance of the
// class compares equal.
// expect_lint: chassis_message_params
final class RenameTodoCommand(final String id, final String title)
    extends Command<void>;

// BAD: fields declared in the body and no `params`.
// expect_lint: chassis_message_params
final class GetTodoQuery extends ReadQuery<String> {
  GetTodoQuery(this.id);

  final String id;
}

// BAD: `params` leaves a field out.
final class MoveTodoCommand(final String id, final int position)
    extends Command<void> {
  @override
  // expect_lint: chassis_message_params
  Map<String, Object?> get params => {'id': id};
}

// GOOD: an abstract intermediate is not checked by itself…
abstract base class TodoTargetedCommand(final String todoId)
    extends Command<void>;

// BAD: …but the concrete message inheriting its field still has no `params`.
// expect_lint: chassis_message_params
final class PinTodoCommand(super.todoId) extends TodoTargetedCommand;

// GOOD: primary-constructor fields, all in `params`.
final class CompleteTodoCommand(final String id, final bool done)
    extends Command<void> {
  @override
  Map<String, Object?> get params => {'id': id, 'done': done};
}

// GOOD: body fields, all in `params`.
final class FindTodosQuery extends ReadQuery<List<String>> {
  FindTodosQuery({required this.search, required this.limit});

  final String search;
  final int limit;

  @override
  Map<String, Object?> get params => {'search': search, 'limit': limit};
}

// GOOD: a field referenced through an expression is covered.
final class ReorderTodosCommand(final List<String> ids) extends Command<void> {
  @override
  Map<String, Object?> get params => {'ids': ids.join(',')};
}

// GOOD: a message without fields needs no `params`.
final class ClearCompletedTodosCommand() extends Command<void>;

// GOOD: a field initialized at its declaration is derived, not an input.
final class WatchTodosByTagQuery(final String tag)
    extends WatchQuery<List<String>> {
  late final String normalizedTag = tag.toLowerCase();

  @override
  Map<String, Object?> get params => {'tag': tag};
}

// GOOD: `params` inherited from an intermediate that covers its own field.
abstract base class ListScopedCommand(final String listId)
    extends Command<void> {
  @override
  Map<String, Object?> get params => {'listId': listId};
}

final class ArchiveListCommand(super.listId) extends ListScopedCommand;

// GOOD: a deliberate omission — a secret that must not reach the logs — is
// suppressed explicitly.
final class SignInCommand(final String email, final String password)
    extends Command<void> {
  @override
  // ignore: chassis_lint/chassis_message_params
  Map<String, Object?> get params => {'email': email};
}

// --- Values: `params` is compared entry by entry with `==`. ---

enum TodoPriority { low, high }

/// No `==`: two equal-looking instances are different values.
class TodoDraft(final String title);

/// Value equality declared.
class TodoId(final String raw) {
  @override
  bool operator ==(Object other) => other is TodoId && other.raw == raw;

  @override
  int get hashCode => raw.hashCode;
}

// BAD: a class without `==` in `params` — two messages carrying equal
// drafts would not be equal.
final class CreateTodoCommand(final TodoDraft draft) extends Command<void> {
  @override
  Map<String, Object?> get params => {
    // expect_lint: chassis_message_params
    'draft': draft,
  };
}

// BAD: a list is compared element by element — and these elements are
// compared by identity.
final class ImportTodosCommand(final List<TodoDraft> drafts)
    extends Command<void> {
  @override
  Map<String, Object?> get params => {
    // expect_lint: chassis_message_params
    'drafts': drafts,
  };
}

// BAD: a closure is never equal to another.
final class FilterTodosQuery(final bool Function(String title) keep)
    extends ReadQuery<List<String>> {
  @override
  Map<String, Object?> get params => {
    // expect_lint: chassis_message_params
    'keep': keep,
  };
}

// GOOD: every one of these has value equality — core values, an enum, a
// `Type`, collections and a record of them, a class that declares `==`.
final class ScheduleTodoCommand(
  final bool pinned,
  final int position,
  final double weight,
  final String title,
  final DateTime due,
  final Duration reminder,
  final Uri link,
  final TodoPriority priority,
  final List<String> tags,
  final Map<String, int> counters,
  final (String, {int rank}) slot,
  final TodoId id,
) extends Command<void> {
  @override
  Map<String, Object?> get params => {
    'pinned': pinned,
    'position': position,
    'weight': weight,
    'title': title,
    'due': due,
    'reminder': reminder,
    'link': link,
    'priority': priority,
    'kind': ScheduleTodoCommand,
    'tags': tags,
    'counters': counters,
    'slot': slot,
    'id': id,
  };
}

// GOOD: the identifying field of a class without `==`, instead of the
// instance.
final class DiscardDraftCommand(final TodoDraft draft) extends Command<void> {
  @override
  Map<String, Object?> get params => {'draft': draft.title};
}

// GOOD: `Object`/`dynamic` say nothing about equality — left alone.
final class TagTodoCommand(final Object tag) extends Command<void> {
  @override
  Map<String, Object?> get params => {'tag': tag};
}
