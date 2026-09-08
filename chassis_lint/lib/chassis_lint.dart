/// Analyzer plugin rules enforcing the chassis framework doctrine.
///
/// Nineteen warning rules covering ViewModel discipline (visible error
/// paths, no await, no raw dispatch, no repositories, no manual
/// subscriptions, the `{super.mediator}` testing seam, no stringified
/// errors), widget discipline (no dispatch, no raw `Provider.value` on a
/// ViewModel), message and handler shape/naming, and rendering/wiring
/// hygiene (`valueOrNull ?? fallback`, catching `ChassisError`, global
/// mediators, `Chassis.initialize` in tests).
///
/// The plugin entry point lives in `main.dart` (an analysis-server
/// convention); this library only exposes the rules themselves.
library;

export 'src/handler_naming.dart';
export 'src/handler_stateless.dart';
export 'src/message_naming.dart';
export 'src/message_shape.dart';
export 'src/missing_handler_annotation.dart';
export 'src/no_async_fallback.dart';
export 'src/no_await_in_view_model.dart';
export 'src/no_catch_chassis_error.dart';
export 'src/no_dispatch_in_widget.dart';
export 'src/no_freezed_message.dart';
export 'src/no_global_mediator.dart';
export 'src/no_initialize_in_tests.dart';
export 'src/no_manual_subscription_in_view_model.dart';
export 'src/no_raw_dispatch_in_view_model.dart';
export 'src/no_repository_in_view_model.dart';
export 'src/no_stringified_error.dart';
export 'src/provider_value_with_view_model.dart';
export 'src/view_model_testing_seam.dart';
export 'src/visible_error_path.dart';
