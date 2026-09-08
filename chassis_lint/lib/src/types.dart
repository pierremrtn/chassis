import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

/// Whether [element] is the class [name] declared in [packageName].
bool _isFrom(InterfaceElement element, String name, String packageName) {
  if (element.name != name) return false;
  final uri = element.library.uri;
  return uri.scheme == 'package' && uri.pathSegments.first == packageName;
}

/// Whether [element] is the class [name] declared in `dart:`[libraryName].
bool _isFromDart(InterfaceElement element, String name, String libraryName) {
  if (element.name != name) return false;
  final uri = element.library.uri;
  return uri.scheme == 'dart' && uri.pathSegments.first == libraryName;
}

/// Whether [element] is, or transitively subtypes (extends, implements, or
/// mixes in), the class [name] declared in [packageName].
bool _isAssignableTo(
  InterfaceElement element,
  String name,
  String packageName,
) =>
    _isFrom(element, name, packageName) ||
    element.allSupertypes.any(
      (supertype) => _isFrom(supertype.element, name, packageName),
    );

/// Whether [element] is, or transitively subtypes, the class [name] declared
/// in `dart:`[libraryName].
bool _isAssignableToDart(
  InterfaceElement element,
  String name,
  String libraryName,
) =>
    _isFromDart(element, name, libraryName) ||
    element.allSupertypes.any(
      (supertype) => _isFromDart(supertype.element, name, libraryName),
    );

// --- Presentation-side types ---

/// Whether [element] declares a class whose supertype chain includes
/// chassis_flutter's `ViewModel` (including `ViewModel` itself).
bool isViewModelClass(InterfaceElement element) =>
    _isAssignableTo(element, 'ViewModel', 'chassis_flutter');

/// Whether [element]'s direct superclass is `ViewModel` itself — the
/// boundary where the `{super.mediator}` testing seam must be forwarded
/// (deeper subclasses inherit the chain).
bool isDirectViewModelSubclass(InterfaceElement element) {
  final supertype = element.supertype;
  return supertype != null &&
      _isFrom(supertype.element, 'ViewModel', 'chassis_flutter');
}

/// Whether [element] declares a class in Flutter's widget layer — a subtype
/// of `Widget` or `State`.
bool isWidgetOrStateClass(InterfaceElement element) =>
    _isAssignableTo(element, 'Widget', 'flutter') ||
    _isAssignableTo(element, 'State', 'flutter');

/// Whether [node] sits inside a class extending `ViewModel`.
bool isInViewModelClass(AstNode node) {
  final element = node
      .thisOrAncestorOfType<ClassDeclaration>()
      ?.declaredFragment
      ?.element;
  return element != null && isViewModelClass(element);
}

/// Whether [element] is chassis_flutter's static `Chassis` installer.
bool isChassisClass(InterfaceElement element) =>
    _isFrom(element, 'Chassis', 'chassis_flutter');

/// Whether [element] is provider's `Provider` class itself (not a subtype:
/// chassis's own `ViewModelProvider` extends it and is the sanctioned form).
bool isProviderClass(InterfaceElement element) =>
    _isFrom(element, 'Provider', 'provider');

// --- Mediator ---

/// Whether [type] is a "mediator type" — the same convention as
/// chassis_builder's `_rejectMediatorDependency`: a subtype of `Mediator`
/// (from package:chassis), or a type declared in a generated library whose
/// file name ends with `.chassis.dart`.
bool isMediatorType(DartType? type) {
  if (type is! InterfaceType) return false;
  final element = type.element;
  if (_isAssignableTo(element, 'Mediator', 'chassis')) return true;
  return element.library.uri.path.endsWith('.chassis.dart');
}

// --- Messages ---

/// Whether [element] declares a chassis message (`Command` or `Query`
/// subtype).
bool isMessageClass(InterfaceElement element) =>
    isCommandClass(element) || _isAssignableTo(element, 'Query', 'chassis');

/// Whether [element] subtypes chassis's `Command`.
bool isCommandClass(InterfaceElement element) =>
    _isAssignableTo(element, 'Command', 'chassis');

/// Whether [element] subtypes chassis's `ReadQuery`.
bool isReadQueryClass(InterfaceElement element) =>
    _isAssignableTo(element, 'ReadQuery', 'chassis');

/// Whether [element] subtypes chassis's `WatchQuery`.
bool isWatchQueryClass(InterfaceElement element) =>
    _isAssignableTo(element, 'WatchQuery', 'chassis');

// --- Handlers ---

const _handlerInterfaceNames = {
  'CommandHandler',
  'ReadHandler',
  'WatchHandler',
};

/// The chassis handler interfaces (`CommandHandler`, `ReadHandler`,
/// `WatchHandler`) that [element] implements, as instantiated types — the
/// first type argument of each is the handled message type.
List<InterfaceType> handlerInterfacesOf(InterfaceElement element) => [
  for (final supertype in element.allSupertypes)
    if (_handlerInterfaceNames.contains(supertype.element.name) &&
        supertype.element.library.uri.scheme == 'package' &&
        supertype.element.library.uri.pathSegments.first == 'chassis')
      supertype,
];

// --- Annotations ---

/// Whether [annotation] resolves to the top-level [constant] or a
/// constructor of [type], declared in [packageName]. Covers both the
/// `@constant` and `@Type()` spellings.
bool _annotationMatches(
  Annotation annotation, {
  required String constant,
  required String type,
  required String packageName,
}) {
  final element = annotation.element;
  if (element == null) return false;
  final uri = element.library?.uri;
  if (uri == null ||
      uri.scheme != 'package' ||
      uri.pathSegments.first != packageName) {
    return false;
  }
  if (element is ConstructorElement) {
    return element.enclosingElement.name == type;
  }
  return element.name == constant;
}

/// Whether [node] carries chassis's `@chassisHandler` annotation.
bool hasChassisHandlerAnnotation(ClassDeclaration node) => node.metadata.any(
  (annotation) => _annotationMatches(
    annotation,
    constant: 'chassisHandler',
    type: 'ChassisHandler',
    packageName: 'chassis',
  ),
);

/// Whether [annotation] is freezed's `@freezed`/`@Freezed(...)`.
bool isFreezedAnnotation(Annotation annotation) => _annotationMatches(
  annotation,
  constant: 'freezed',
  type: 'Freezed',
  packageName: 'freezed_annotation',
);

// --- Value types ---

/// Whether [type] is chassis's `ChassisError` (or a subtype).
bool isChassisErrorType(DartType? type) =>
    type is InterfaceType &&
    _isAssignableTo(type.element, 'ChassisError', 'chassis');

/// Whether [type] is chassis's `Async<T>` (or a subtype).
bool isAsyncType(DartType? type) =>
    type is InterfaceType && _isAssignableTo(type.element, 'Async', 'chassis');

/// Whether [type] is a `dart:async` `Stream` (or a subtype).
bool isStreamType(DartType? type) =>
    type is InterfaceType &&
    _isAssignableToDart(type.element, 'Stream', 'async');

/// The class name of [type] when it follows the repository naming
/// convention, or `null` when it does not.
String? repositoryTypeName(DartType? type) {
  if (type is! InterfaceType) return null;
  final name = type.element.name;
  return name != null && name.endsWith('Repository') ? name : null;
}

// --- AST conveniences ---

/// The element declared by [node], if resolved.
InterfaceElement? classElementOf(ClassDeclaration node) =>
    node.declaredFragment?.element;

/// The members of [node]'s body (empty for `;` bodies).
List<ClassMember> membersOf(ClassDeclaration node) {
  final body = node.body;
  return body is BlockClassBody ? body.members : const [];
}
