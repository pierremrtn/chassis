// GOOD case for `chassis_no_initialize_in_tests` (the rule only watches
// the test directory) and `chassis_no_global_mediator`: the sanctioned
// installation point is Chassis.initialize in lib code, no global held.

import 'package:chassis_flutter/chassis_flutter.dart';

void bootstrap() => Chassis.initialize(Mediator());
