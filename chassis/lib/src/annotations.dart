import 'package:meta/meta_meta.dart';

/// Annotation used to mark a class as a Chassis handler.
///
/// Classes annotated with [ChassisHandler] are picked up by the code
/// generator and registered in the constructor of the app mediator: every
/// handler declared under `lib/` of the [ChassisApp] library's package,
/// plus the handlers of the modules it lists.
class const ChassisHandler();

/// Annotation instance to be used on handler classes.
const chassisHandler = ChassisHandler();

/// Marks a command or query class as intentionally having no handler yet.
///
/// The generator fails the build when a concrete message of the app — one
/// declared under `lib/` of the `@ChassisApp` library's package, in a
/// module, or in what they import from other packages — has no
/// `@chassisHandler` handler: a dispatch of that message could only throw
/// at runtime. Annotate a message with
/// [unhandledMessage] to opt out while it is being written:
///
/// ```dart
/// @unhandledMessage // handler comes in the next commit
/// final class ExportDataCommand extends Command<void> {}
/// ```
class const UnhandledMessage();

/// Annotation instance to be used on message classes without a handler.
const unhandledMessage = UnhandledMessage();

/// Marks a class as a Chassis module declaration.
///
/// A module is a shareable package exposing handlers. Its single role is
/// cross-package handler discovery: the generator lists the files of the
/// app's own package only, so handlers living in another package are found
/// when that package's module class is listed in
/// `@ChassisApp(modules: [...])`. The module class itself generates
/// nothing — it marks the library whose imports and exports the app-side
/// generator follows, within the module's package.
///
/// The annotated class must live in a library that (transitively) imports
/// or exports every handler of the package — typically the package barrel.
/// The module's own build fails when a handler is left out.
///
/// ```dart
/// // package auth — lib/auth.dart
/// @chassisModule
/// final class AuthModule {}
///
/// // app — composition root
/// @ChassisApp(modules: [AuthModule])
/// library;
/// ```
class const ChassisModule();

/// Annotation instance to be used on module declaration classes.
const chassisModule = ChassisModule();

/// Marks a library as the Chassis composition root of an application.
///
/// Annotate the library directive of a dedicated file, conventionally
/// `lib/mediator.dart`:
///
/// ```dart
/// @ChassisApp(modules: [AuthModule], mediatorName: 'AppMediator')
/// library;
/// // generates: class AppMediator extends Mediator { AppMediator({...}) }
/// ```
///
/// The generator creates a concrete mediator (in `<file>.chassis.dart`)
/// that extends `Mediator` and registers every handler in its constructor:
/// every handler declared under `lib/` of the app's own package — imported
/// by the annotated library or not — plus the handlers of each listed
/// module. Handler dependencies become required named constructor
/// parameters: one per type, or per parameter name for `dart:core` types.
/// Dispatch messages through the inherited `run`/`read`/`watch` —
/// middlewares always apply.
///
/// The build fails when a concrete command or query of the app has no
/// handler (`HandlerNotRegisteredError` would be the runtime alternative);
/// annotate such a message with [unhandledMessage] to opt out while its
/// handler is being written.
@Target({TargetKind.library})
class const ChassisApp({
  /// Module declaration classes (annotated with [ChassisModule]) whose
  /// handlers are composed into the generated mediator.
  final List<Type> modules = const [],

  /// Name of the generated mediator class.
  final String mediatorName = 'AppMediator',
});
