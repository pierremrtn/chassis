// Fixtures for `chassis_view_model_testing_seam`.
//
// Classes extending ViewModel directly forward {super.mediator} — the seam
// tests use to inject a fake without touching the Chassis static.

import 'package:chassis_flutter/chassis_flutter.dart';

// BAD: no seam — tests can only inject through Chassis.initialize.
class SealedOffViewModel extends ViewModel<int, Object> {
  // expect_lint: chassis_view_model_testing_seam
  SealedOffViewModel() : super(0);
}

// GOOD: the seam is forwarded.
class SeamViewModel extends ViewModel<int, Object> {
  SeamViewModel({super.mediator}) : super(0);
}

// GOOD: deeper subclasses inherit the chain — only the direct subclass is
// checked.
class DeepViewModel extends SeamViewModel {}
