// Fixtures for `chassis_run_key_result_type`.
//
// Runs sharing a key hand their result to one another (droppable,
// sequential, debounce coalescing), so inside one ViewModel every
// run()/read() passing the same explicit key must have the same result
// type. The first run on the key, in source order, sets it.

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class KeyedViewModel extends ViewModel<int, Object> {
  KeyedViewModel({super.mediator}) : super(0);

  static const _todosKey = 'todos';

  // GOOD: the first run on #todos sets its result type — String.
  void save(String title) => run(
    SaveTodoCommand(title),
    key: #todos,
    policy: const RunPolicy.sequential(),
    onState: (_) => setState(state + 1),
  );

  // GOOD: same key, same result type.
  void saveAgain(String title) => run(
    SaveTodoCommand(title),
    key: #todos,
    policy: const RunPolicy.sequential(),
    onState: (_) => setState(state + 1),
  );

  // BAD: same key, but a List<String> result — the queue would hand a
  // String run's future to a List<String> caller.
  void load() => read(
    LoadTodosQuery(),
    // expect_lint: chassis_run_key_result_type
    key: #todos,
    policy: const RunPolicy.sequential(),
    onState: (_) => setState(state + 1),
  );

  // GOOD: a constant key used with one result type only.
  void saveConstantKey(String title) => run(
    SaveTodoCommand(title),
    key: _todosKey,
    onState: (_) => setState(state + 1),
  );

  // BAD: the same constant, another result type.
  void loadConstantKey() => read(
    LoadTodosQuery(),
    // expect_lint: chassis_run_key_result_type
    key: _todosKey,
    onState: (_) => setState(state + 1),
  );

  // GOOD: distinct keys for distinct result types.
  void loadOwnKey() =>
      read(LoadTodosQuery(), key: #load, onState: (_) => setState(state + 1));

  // GOOD: a key that is a parameter (or a local) is not compared — two
  // methods' `key` have nothing in common but the name.
  void saveWith(Object key, String title) => run(
    SaveTodoCommand(title),
    key: key,
    onState: (_) => setState(state + 1),
  );

  void loadWith(Object key) =>
      read(LoadTodosQuery(), key: key, onState: (_) => setState(state + 1));

  // GOOD: default keys (the message class) cannot collide across types.
  void saveDefaultKey(String title) =>
      run(SaveTodoCommand(title), onState: (_) => setState(state + 1));
}

// GOOD: another ViewModel is another key space.
class OtherKeyedViewModel extends ViewModel<int, Object> {
  OtherKeyedViewModel({super.mediator}) : super(0);

  void load() =>
      read(LoadTodosQuery(), key: #todos, onState: (_) => setState(state + 1));
}
