// Fixtures for `chassis_visible_error_path` (E1).
//
// run()/read()/watch() on a ViewModel must include onState or onError
// among their named arguments; onSuccess or onData alone (or no callbacks)
// leaves failures invisible.

// ignore_for_file: unnecessary_this

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class E1ViewModel extends ViewModel<int, Object> {
  E1ViewModel({super.mediator}) : super(0);

  // BAD: onSuccess alone — the error path is invisible.
  void saveWithSuccessOnly() =>
      // expect_lint: chassis_visible_error_path
      run(SaveTodoCommand('a'), onSuccess: (_) => setState(state + 1));

  // BAD: no callbacks at all.
  void saveWithNothing() =>
      // expect_lint: chassis_visible_error_path
      run(SaveTodoCommand('b'));

  // BAD: read() has the same contract as run().
  void loadWithSuccessOnly() =>
      // expect_lint: chassis_visible_error_path
      read(LoadTodosQuery(), onSuccess: (_) => setState(state + 1));

  // GOOD: onState fires for every transition, including errors.
  void saveWithOnState() =>
      run(SaveTodoCommand('c'), onState: (_) => setState(state + 1));

  // GOOD: onError on top of onSuccess makes failures visible.
  void saveWithOnError() => run(
    SaveTodoCommand('d'),
    onSuccess: (_) => setState(state + 1),
    onError: (error, stack) => sendEvent(error),
  );

  // GOOD: read() with onState.
  void loadWithOnState() =>
      read(LoadTodosQuery(), onState: (_) => setState(state + 1));

  // BAD: onData alone passes watch()'s runtime assert, and every error of
  // the stream is dropped.
  void watchWithDataOnly() =>
      // expect_lint: chassis_visible_error_path
      watch(WatchTodosQuery(), onData: (_) => setState(state + 1));

  // BAD: onDone says nothing about failures either.
  void watchWithDoneOnly() =>
      // expect_lint: chassis_visible_error_path
      watch(WatchTodosQuery(), onDone: () => setState(0));

  // GOOD: watch() with onState.
  void watchWithOnState() =>
      watch(WatchTodosQuery(), onState: (_) => setState(state + 1));

  // GOOD: onError on top of onData makes stream errors visible.
  void watchWithOnError() => watch(
    WatchTodosQuery(),
    onData: (_) => setState(state + 1),
    onError: (error, stack) => sendEvent(error),
  );
}

class E1SubViewModel extends E1ViewModel {
  // BAD: an explicit-target dispatch is checked too.
  void saveViaThis() =>
      // expect_lint: chassis_visible_error_path
      this.run(SaveTodoCommand('e'), onSuccess: (_) => setState(state + 1));
}

// GOOD: an unrelated `run` method is not ViewModel.run.
class NotAViewModel {
  void run(String command, {void Function(String value)? onSuccess}) {}

  void call() => run('x', onSuccess: (_) {});
}
