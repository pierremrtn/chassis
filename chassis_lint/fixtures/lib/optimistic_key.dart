// Fixtures for `chassis_optimistic_key`.
//
// Runs pending on one key share one rollback record, and the default key is
// the message class. An optimistic run whose message carries arguments, and
// whose policy lets it overlap another, must name what it writes — or two
// runs for different arguments roll back to each other's data.

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class OptimisticViewModel extends ViewModel<Async<String>, Object> {
  OptimisticViewModel({super.mediator}) : super(const Async.loading());

  final RunPolicy _policy = const RunPolicy.droppable();

  // BAD: no key, no policy (concurrent by default): renaming two todos at
  // once shares one rollback record.
  void rename(String title) =>
      // expect_lint: chassis_optimistic_key
      run(
        SaveTodoCommand(title),
        current: state,
        optimistic: AsyncData(title),
        onState: setState,
      );

  // BAD: restartable still lets the superseded run and its successor be
  // pending together.
  void renameRestartable(String title) =>
      // expect_lint: chassis_optimistic_key
      run(
        SaveTodoCommand(title),
        policy: const RunPolicy.restartable(),
        current: state,
        optimistic: AsyncData(title),
        onState: setState,
      );

  // BAD: so does a queue — the dot-shorthand form is read too.
  void renameSequential(String title) =>
      // expect_lint: chassis_optimistic_key
      run(
        SaveTodoCommand(title),
        policy: const .sequential(),
        current: state,
        optimistic: AsyncData(title),
        onState: setState,
      );

  // GOOD: the key names what the run writes.
  void renameKeyed(String id, String title) => run(
    SaveTodoCommand(title),
    key: (SaveTodoCommand, id),
    current: state,
    optimistic: AsyncData(title),
    onState: setState,
  );

  // GOOD: droppable — a second call never dispatches while the first is
  // pending, so nothing overlaps on the key.
  void renameDroppable(String title) => run(
    SaveTodoCommand(title),
    policy: const RunPolicy.droppable(),
    current: state,
    optimistic: AsyncData(title),
    onState: setState,
  );

  // GOOD: the dot-shorthand droppable.
  void renameDroppableShorthand(String title) => run(
    SaveTodoCommand(title),
    policy: const .droppable(),
    current: state,
    optimistic: AsyncData(title),
    onState: setState,
  );

  // GOOD: a policy the rule cannot read is left alone.
  void renameUnknownPolicy(String title) => run(
    SaveTodoCommand(title),
    policy: _policy,
    current: state,
    optimistic: AsyncData(title),
    onState: setState,
  );

  // GOOD: not optimistic.
  void renamePlain(String title) =>
      run(SaveTodoCommand(title), current: state, onState: setState);
}

class OptimisticListViewModel extends ViewModel<Async<List<String>>, Object> {
  OptimisticListViewModel({super.mediator}) : super(const Async.loading());

  // GOOD: a message built without arguments has one instance — every run
  // of it writes the same data, which is what sharing a key means.
  void refresh() => read(
    LoadTodosQuery(),
    current: state,
    optimistic: const AsyncData<List<String>>([]),
    onState: setState,
  );
}
