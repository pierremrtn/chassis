/// The analyzer plugin entry point.
///
/// The analysis server generates code that imports this library and
/// references the top-level [plugin] variable — the file must live at
/// `lib/main.dart` and the variable must be named `plugin`.
library;

import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';

import 'chassis_lint.dart';

/// The chassis_lint plugin instance loaded by the analysis server.
final plugin = ChassisLintPlugin();

/// Registers the chassis rules as warning rules: enabled by default for any
/// package that lists the plugin, individually disableable via the
/// `diagnostics:` section of `analysis_options.yaml`.
class ChassisLintPlugin extends Plugin {
  @override
  String get name => 'chassis_lint';

  @override
  void register(PluginRegistry registry) {
    // ViewModel discipline.
    registry.registerWarningRule(ChassisVisibleErrorPath());
    registry.registerWarningRule(ChassisNoAwaitInViewModel());
    registry.registerWarningRule(ChassisNoRawDispatchInViewModel());
    registry.registerWarningRule(ChassisNoRepositoryInViewModel());
    registry.registerWarningRule(ChassisNoManualSubscriptionInViewModel());
    registry.registerWarningRule(ChassisViewModelTestingSeam());
    registry.registerWarningRule(ChassisNoStringifiedError());
    registry.registerWarningRule(ChassisRunKeyResultType());
    registry.registerWarningRule(ChassisOptimisticKey());
    // Widget discipline.
    registry.registerWarningRule(ChassisNoDispatchInWidget());
    registry.registerWarningRule(ChassisProviderValueWithViewModel());
    // Messages.
    registry.registerWarningRule(ChassisMessageShape());
    registry.registerWarningRule(ChassisMessageNaming());
    registry.registerWarningRule(ChassisMessageParams());
    registry.registerWarningRule(ChassisNoFreezedMessage());
    // Handlers.
    registry.registerWarningRule(ChassisHandlerNaming());
    registry.registerWarningRule(ChassisHandlerStateless());
    registry.registerWarningRule(ChassisMissingHandlerAnnotation());
    // Rendering & wiring.
    registry.registerWarningRule(ChassisNoAsyncFallback());
    registry.registerWarningRule(ChassisNoCatchChassisError());
    registry.registerWarningRule(ChassisNoGlobalMediator());
    registry.registerWarningRule(ChassisNoMediatorDependency());
    registry.registerWarningRule(ChassisNoInitializeInTests());
  }
}
