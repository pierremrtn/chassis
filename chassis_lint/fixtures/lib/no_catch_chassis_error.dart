// Fixtures for `chassis_no_catch_chassis_error`.
//
// ChassisError and its subtypes are wiring errors: never caught, always
// fixed.

import 'package:chassis/chassis.dart';

import 'messages.dart';

Future<void> dispatchDefensively(Mediator mediator) async {
  try {
    await mediator.run(SaveTodoCommand('a'));
    // expect_lint: chassis_no_catch_chassis_error
  } on HandlerNotRegisteredError {
    rethrow;
  }

  try {
    await mediator.run(SaveTodoCommand('b'));
    // expect_lint: chassis_no_catch_chassis_error
  } on ChassisError catch (_) {
    rethrow;
  }

  // GOOD: domain failures are catchable.
  try {
    await mediator.run(SaveTodoCommand('c'));
  } on FormatException {
    rethrow;
  }
}
