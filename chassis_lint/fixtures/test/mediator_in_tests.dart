// GOOD case for `chassis_no_mediator_dependency`: the rule leaves test/
// alone — a test helper may hold the mediator it stubs.

import 'package:chassis/chassis.dart';

class TodoScenario(final Mediator mediator) {
  Future<void> seed() async {}
}
