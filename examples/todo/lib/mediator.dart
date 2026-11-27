@ChassisApp(mediatorName: 'AppMediator')
library;

import 'package:chassis/chassis.dart';

// The generator registers every @chassisHandler declared under lib/ —
// there is nothing to import here.

// Re-export the generated mediator so main.dart imports only this file.
export 'package:todo_app/mediator.chassis.dart';
