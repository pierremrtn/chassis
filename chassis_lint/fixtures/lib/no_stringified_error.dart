// Fixtures for `chassis_no_stringified_error`.
//
// Failure events carry the error object — stringifying it kills the
// pattern-matching that error rendering relies on.

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

class SaverViewModel extends ViewModel<int, Object> {
  SaverViewModel({super.mediator}) : super(0);

  // BAD: toString() in the failure event.
  void saveA() => run(
    SaveTodoCommand('a'),
    onState: (_) => setState(state + 1),
    onError: (error, stack) {
      // expect_lint: chassis_no_stringified_error
      sendEvent(error.toString());
    },
  );

  // BAD: interpolation is stringification too.
  void saveB() => run(
    SaveTodoCommand('b'),
    onState: (_) => setState(state + 1),
    onError: (error, stack) {
      // expect_lint: chassis_no_stringified_error
      sendEvent('save failed: $error');
    },
  );

  // GOOD: the error object travels in the event.
  void saveC() => run(
    SaveTodoCommand('c'),
    onState: (_) => setState(state + 1),
    onError: (error, stack) => sendEvent(error),
  );
}
