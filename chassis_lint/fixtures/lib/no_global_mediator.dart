// Fixtures for `chassis_no_global_mediator`.
//
// The mediator is installed with Chassis.initialize (see bootstrap.dart),
// never stored in a global variable.

import 'package:chassis/chassis.dart';

import 'app.chassis.dart';

// BAD: a global mediator.
// expect_lint: chassis_no_global_mediator
final Mediator globalMediator = Mediator();

// BAD: generated mediator types count too.
// expect_lint: chassis_no_global_mediator
final generatedMediator = GeneratedAppMediator();

// GOOD: non-mediator globals are none of this rule's business.
const fixturePackageName = 'chassis_lint_fixtures';
