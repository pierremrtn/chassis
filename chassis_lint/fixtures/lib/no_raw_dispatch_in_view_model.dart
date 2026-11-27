// Fixtures for `chassis_no_raw_dispatch_in_view_model`.
//
// ViewModels never hold a mediator nor invoke one directly: raw dispatch
// bypasses RunPolicy, the Async lifecycle, and the event buffer.

import 'package:chassis_flutter/chassis_flutter.dart';

import 'messages.dart';

// BAD: a ViewModel with its own mediator, dispatching around run().
class RawDispatchViewModel extends ViewModel<int, Object> {
  RawDispatchViewModel(this._mediator, {super.mediator}) : super(0);

  // expect_lint: chassis_no_raw_dispatch_in_view_model
  final Mediator _mediator;

  void syncAll() {
    // expect_lint: chassis_no_raw_dispatch_in_view_model
    _mediator.run(SaveTodoCommand('x'));
  }
}

// GOOD: the inherited dispatch methods (see e1/e2/e3 fixtures). A
// non-ViewModel class holding a mediator is no better — see
// no_mediator_dependency.dart.
