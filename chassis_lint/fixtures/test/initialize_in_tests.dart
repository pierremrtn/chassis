// Fixtures for `chassis_no_initialize_in_tests` — the BAD side lives here
// because the rule only fires under test/.

import 'package:chassis_flutter/chassis_flutter.dart';

void main() {
  // BAD: shared mutable state across the whole test run; inject the fake
  // through the ViewModel's mediator: parameter instead.
  // expect_lint: chassis_no_initialize_in_tests
  Chassis.initialize(Mediator());
}
