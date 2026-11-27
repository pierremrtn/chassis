import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:build/build.dart';
import 'package:code_builder/code_builder.dart' hide FunctionType, RecordType;
import 'package:glob/glob.dart';
import 'package:source_gen/source_gen.dart';

const _handlerChecker = TypeChecker.typeNamedLiterally(
  'ChassisHandler',
  inPackage: 'chassis',
);
const _moduleChecker = TypeChecker.typeNamedLiterally(
  'ChassisModule',
  inPackage: 'chassis',
);
const _appChecker = TypeChecker.typeNamedLiterally(
  'ChassisApp',
  inPackage: 'chassis',
);
const _mediatorChecker = TypeChecker.typeNamedLiterally(
  'Mediator',
  inPackage: 'chassis',
);
const _unhandledMessageChecker = TypeChecker.typeNamedLiterally(
  'UnhandledMessage',
  inPackage: 'chassis',
);

/// Generates the concrete app mediator for libraries annotated with
/// `@ChassisApp` (on the library directive).
///
/// The generated class extends `Mediator`, takes every handler dependency as
/// a required named constructor parameter (one per type — or per parameter
/// name for `dart:core` types, which say nothing about what a value is), and
/// registers all handlers in its constructor. Dispatch happens through the
/// inherited `run`/`read`/`watch` — no per-message methods are generated.
///
/// Discovery covers the whole app package: every library under `lib/` is
/// scanned for `@chassisHandler` classes and for messages, whether or not
/// the `@ChassisApp` library imports it. A build step can only list the
/// files of its own package, so handlers living in another package are
/// found through `@ChassisApp(modules: [...])`: `@chassisModule` classes
/// generate nothing, they mark the library whose import graph leads to the
/// package's handlers. The generator validates module libraries so wiring
/// mistakes — including a handler the module library does not reach — fail
/// the module's own build.
///
/// Any wiring mistake (missing constructor, unknown module, a reachable
/// message without a handler, ...) fails the build with an actionable error.
/// This generator never emits a partial mediator.
class ChassisGenerator extends Generator {
  const ChassisGenerator();

  @override
  Future<String?> generate(LibraryReader library, BuildStep buildStep) async {
    final specs = <Spec>[];

    // Resolving every library of the package is only worth it for the few
    // libraries that declare a module or the app.
    List<LibraryElement>? resolved;
    Future<List<LibraryElement>> packageLibraries() async =>
        resolved ??= await _packageLibraries(buildStep);

    for (final classElement in library.classes) {
      if (_moduleChecker.hasAnnotationOfExact(classElement)) {
        _validateModule(classElement, await packageLibraries());
      }
      if (_appChecker.hasAnnotationOfExact(classElement)) {
        throw InvalidGenerationSourceError(
          '@ChassisApp annotates the class ${classElement.name}, but it must '
          'annotate the library directive. Remove the class and put the '
          'annotation at the top of the file:\n'
          '  @ChassisApp(...)\n'
          '  library;',
          element: classElement,
        );
      }
    }

    final appAnnotation = _appChecker.firstAnnotationOfExact(library.element);
    if (appAnnotation != null) {
      specs.add(
        _generateAppMediator(
          library.element,
          ConstantReader(appAnnotation),
          await packageLibraries(),
        ),
      );
    }

    if (specs.isEmpty) return null;

    final lib = Library((l) => l..body.addAll(specs));
    final emitted = lib.accept(DartEmitter.scoped(useNullSafetySyntax: true));
    return '$emitted';
  }

  // --- Module validation ---

  /// Every library under `lib/` of the build step's package, in path order.
  ///
  /// Generated files are skipped: this builder's own output cannot be read
  /// from the step that writes it, and `.g.dart`/`.freezed.dart` outputs
  /// declare neither handlers nor messages.
  Future<List<LibraryElement>> _packageLibraries(BuildStep buildStep) async {
    final assets = await buildStep.findAssets(Glob('lib/**.dart')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final libraries = <LibraryElement>[];
    for (final asset in assets) {
      if (asset.path.endsWith('.chassis.dart') ||
          asset.path.endsWith('.g.dart') ||
          asset.path.endsWith('.freezed.dart')) {
        continue;
      }
      if (!await buildStep.resolver.isLibrary(asset)) continue;
      try {
        libraries.add(await buildStep.resolver.libraryFor(asset));
      } on NonLibraryAssetException {
        continue;
      }
    }
    return libraries;
  }

  /// Validates a `@chassisModule` declaration without generating anything.
  ///
  /// Modules exist for cross-package handler discovery only: the app-side
  /// generator walks the module's import graph (scoped to the module's
  /// package) to find its handlers. Validating here gives the module's own
  /// build early feedback on wiring mistakes.
  void _validateModule(
    ClassElement moduleClass,
    List<LibraryElement> packageLibraries,
  ) {
    final scan = _scan([moduleClass.library]);
    if (scan.handlers.isEmpty) {
      throw InvalidGenerationSourceError(
        'No @chassisHandler class is reachable from the library declaring '
        '${moduleClass.name}. A chassis module must be declared in a library '
        'that (transitively) imports every handler of the package — '
        'typically the package barrel.',
        element: moduleClass,
      );
    }
    _toOperations(moduleClass, scan.handlers);
    _rejectUnreachableModuleHandlers(moduleClass, scan, packageLibraries);
  }

  /// Fails the module's build when a `@chassisHandler` of its package is
  /// reached by no module library.
  ///
  /// The app-side generator cannot list another package's files — it only
  /// follows the imports of the module library — so such a handler would
  /// stay unregistered in every app composing the module, silently.
  void _rejectUnreachableModuleHandlers(
    ClassElement moduleClass,
    _LibraryScan moduleScan,
    List<LibraryElement> packageLibraries,
  ) {
    final reached = {for (final h in moduleScan.handlers) _elementKey(h)};
    for (final library in packageLibraries) {
      if (library == moduleClass.library) continue;
      if (!library.classes.any(_moduleChecker.hasAnnotationOfExact)) continue;
      reached.addAll(_scan([library]).handlers.map(_elementKey));
    }
    final unreachable = [
      for (final handler in _scan([
        moduleClass.library,
        ...packageLibraries,
      ]).handlers)
        if (!reached.contains(_elementKey(handler))) handler,
    ];
    if (unreachable.isEmpty) return;

    final listing = unreachable
        .map((h) => '  - ${h.name} (${h.library.uri})')
        .join('\n');
    throw InvalidGenerationSourceError(
      'The library declaring ${moduleClass.name} does not reach every '
      '@chassisHandler of package `${_packageOf(moduleClass.library)}`:\n'
      '$listing\n'
      'An app composing the module discovers handlers by following the '
      "imports and exports of the module's library, so these would never "
      'be registered. Import or export their libraries from '
      '${moduleClass.library.uri} — typically the package barrel.',
      element: moduleClass,
    );
  }

  // --- App mediator generation ---

  Class _generateAppMediator(
    LibraryElement appLibrary,
    ConstantReader annotation,
    List<LibraryElement> packageLibraries,
  ) {
    final mediatorName = annotation.read('mediatorName').stringValue;

    // Resolve declared modules.
    final moduleClasses = <ClassElement>[];
    for (final moduleObject in annotation.read('modules').listValue) {
      final type = moduleObject.toTypeValue();
      final element = type is InterfaceType ? type.element : null;
      if (element is! ClassElement ||
          !_moduleChecker.hasAnnotationOfExact(element)) {
        throw InvalidGenerationSourceError(
          '@ChassisApp on library ${appLibrary.uri} lists '
          '`${type ?? moduleObject}` in `modules`, which is not a class '
          'annotated with @chassisModule.',
          element: appLibrary,
        );
      }
      moduleClasses.add(element);
    }

    // Collect handlers and messages: per module (within the module's
    // package), then the app's own (within the app's package).
    final operations = <_Operation>[];
    final seenMessageTypes = <String, _Operation>{};
    final scans = <_LibraryScan>[];

    void addOperations(Element owner, List<ClassElement> handlers) {
      for (final op in _toOperations(owner, handlers)) {
        final messageKey = _elementKey(op.messageType.element);
        final duplicateMessage = seenMessageTypes[messageKey];
        if (duplicateMessage != null) {
          throw InvalidGenerationSourceError(
            'Both ${duplicateMessage.handlerDescription} and '
            '${op.handlerDescription} handle ${op.messageType.element.name}. '
            'Each command/query type must have exactly one handler across '
            'the app and its modules.',
            element: appLibrary,
          );
        }
        seenMessageTypes[messageKey] = op;
        operations.add(op);
      }
    }

    for (final module in moduleClasses) {
      final scan = _scan([module.library]);
      if (scan.handlers.isEmpty) {
        throw InvalidGenerationSourceError(
          'No @chassisHandler class is reachable from the library declaring '
          '${module.name} (the module listed in @ChassisApp on '
          '${appLibrary.uri}). A chassis module must be declared in a '
          'library that (transitively) imports every handler of the package '
          '— typically the package barrel.',
          element: appLibrary,
        );
      }
      scans.add(scan);
      addOperations(module, scan.handlers);
    }
    // The app's own package is scanned whole: a handler or a message is
    // found wherever it lives under lib/, imported by this library or not.
    final appScan = _scan([appLibrary, ...packageLibraries]);
    scans.add(appScan);
    addOperations(appLibrary, appScan.handlers);

    if (operations.isEmpty) {
      throw InvalidGenerationSourceError(
        '@ChassisApp on library ${appLibrary.uri} found no @chassisHandler '
        'class: none declared under lib/ of package '
        '`${_packageOf(appLibrary)}`, and no modules were declared. '
        'Annotate your handler classes with @chassisHandler or declare '
        'modules.',
        element: appLibrary,
      );
    }

    // Handlers found outside the app package and its declared modules are
    // unreachable for registration: warn, don't silently ignore them.
    _warnOnUncoveredHandlers(appLibrary, moduleClasses, scans, mediatorName);

    // A reachable concrete message without a handler could only throw
    // HandlerNotRegisteredError at runtime — fail the build instead.
    _rejectUnhandledMessages(appLibrary, scans, seenMessageTypes);

    final parameters = _mediatorParameters(operations);

    return Class(
      (c) => c
        ..name = mediatorName
        ..extend = refer('Mediator', 'package:chassis/chassis.dart')
        ..docs.add(
          '/// Concrete mediator generated from the `@ChassisApp` library\n'
          '/// `${appLibrary.uri}`.\n'
          '///\n'
          '/// Registers every reachable handler in its constructor. '
          'Dispatch messages\n'
          '/// through the inherited `run`/`read`/`watch`; middlewares '
          'always apply.',
        )
        ..constructors.add(
          Constructor(
            (ctor) => ctor
              ..optionalParameters.addAll(
                parameters.map(
                  (dep) => Parameter(
                    (p) => p
                      ..name = dep.paramName
                      ..type = _referType(dep.type)
                      ..named = true
                      ..required = true,
                  ),
                ),
              )
              ..body = Block.of(operations.map(_registration)),
          ),
        ),
    );
  }

  /// Turns the handlers' constructor dependencies into the mediator's
  /// constructor parameters, in first-seen order, and assigns each
  /// dependency the parameter it is fed from.
  ///
  /// A dependency is identified by its resolved type — library identity,
  /// type arguments and nullability all matter, while aliases of the same
  /// type still share one parameter: every handler asking for a
  /// `UserRepository` receives the same one. A `dart:core` type carries no
  /// such identity (two `String`s are an API key and a base URL), so those
  /// are identified by type *and* parameter name instead. Whatever stays
  /// ambiguous fails the build rather than wiring one value to two roles.
  List<_Dependency> _mediatorParameters(List<_Operation> operations) {
    final dependencies = [for (final op in operations) ...op.dependencies];
    final byName = <String, _Dependency>{};

    // Named dependencies own their name: assign them first, so the outcome
    // does not depend on the order handlers are visited in.
    for (final dep in dependencies.where((d) => d.isIdentifiedByName)) {
      final name = dep.publicName;
      if (name.isEmpty) {
        throw InvalidGenerationSourceError(
          "${dep.handler.name}'s constructor parameter `${dep.name}` has "
          'the dart:core type `${dep.type}`, which the generated mediator '
          'exposes under the name of the parameter. Give it a name.',
          element: dep.handler,
        );
      }
      final existing = byName[name];
      if (existing != null && existing.type != dep.type) {
        throw InvalidGenerationSourceError(
          'The dependency `$name` is declared as `${existing.type}` by '
          '${existing.handler.name} and as `${dep.type}` by '
          '${dep.handler.name}. Dependencies typed with a dart:core type '
          'are matched by parameter name across handlers — one name, one '
          'value — so the generated mediator cannot tell which one `$name` '
          'is. Rename one of the parameters, or wrap the values in '
          'dedicated types.',
          element: dep.handler,
        );
      }
      dep.paramName = name;
      byName[name] ??= dep;
    }

    final byType = <DartType, _Dependency>{};
    for (final dep in dependencies.where((d) => !d.isIdentifiedByName)) {
      final existing = byType[dep.type];
      if (existing != null) {
        dep.paramName = existing.paramName;
        continue;
      }
      var name = dep.typeParamName;
      var suffix = 2;
      while (byName.containsKey(name)) {
        name = '${dep.typeParamName}${suffix++}';
      }
      dep.paramName = name;
      byName[name] = dep;
      byType[dep.type] = dep;
    }

    return [
      for (final dep in dependencies)
        if (identical(byName[dep.paramName], dep)) dep,
    ];
  }

  Code _registration(_Operation op) {
    final handlerRef = refer(
      op.handler.name!,
      op.handler.library.uri.toString(),
    );
    // Dependencies are passed the way the handler declares them: positional
    // parameters positionally, named parameters by their own name.
    final instance = handlerRef.newInstance(
      [
        for (final d in op.dependencies)
          if (!d.isNamed) refer(d.paramName),
      ],
      {
        for (final d in op.dependencies)
          if (d.isNamed) d.name: refer(d.paramName),
      },
    );
    final registerMethod = switch (op.kind) {
      _OperationKind.command => 'registerCommandHandler',
      _ => 'registerQueryHandler',
    };
    return refer(registerMethod).call([instance]).statement;
  }

  /// Warns about `@chassisHandler` classes reachable from the walked graphs
  /// but living in a package that is neither the app's nor a declared
  /// module's: those handlers are never registered.
  void _warnOnUncoveredHandlers(
    LibraryElement appLibrary,
    List<ClassElement> moduleClasses,
    List<_LibraryScan> scans,
    String mediatorName,
  ) {
    final coveredPackages = {
      _packageOf(appLibrary),
      for (final module in moduleClasses) _packageOf(module.library),
    };
    final warned = <String>{};
    for (final scan in scans) {
      for (final handler in scan.foreignHandlers) {
        final package = handler.library.uri.pathSegments.first;
        if (coveredPackages.contains(package)) continue;
        if (!warned.add(_elementKey(handler))) continue;
        log.warning(
          '${handler.name} (${handler.library.uri}) is annotated with '
          '@chassisHandler but belongs to package `$package`, which is '
          'neither the app package nor a declared module — it will NOT be '
          'registered on $mediatorName. If the package declares a '
          '@chassisModule class, add it to @ChassisApp(modules: [...]).',
        );
      }
    }
  }

  /// Fails the build when a reachable concrete message has no handler.
  ///
  /// Messages annotated with `@unhandledMessage` are skipped.
  void _rejectUnhandledMessages(
    LibraryElement appLibrary,
    List<_LibraryScan> scans,
    Map<String, _Operation> handledMessages,
  ) {
    final orphans = <ClassElement>[];
    final seen = <String>{};
    for (final scan in scans) {
      for (final message in scan.messages) {
        final key = _elementKey(message);
        if (handledMessages.containsKey(key)) continue;
        if (!seen.add(key)) continue;
        if (_unhandledMessageChecker.hasAnnotationOfExact(
          message,
          throwOnUnresolved: false,
        )) {
          continue;
        }
        orphans.add(message);
      }
    }
    if (orphans.isEmpty) return;

    final listing = orphans
        .map((m) => '  - ${m.name} (${m.library.uri})')
        .join('\n');
    final label = orphans.length == 1
        ? 'this message, which is'
        : 'these messages, which are';
    throw InvalidGenerationSourceError(
      'No handler is registered for $label in the scope of the @ChassisApp '
      'library ${appLibrary.uri} — package `${_packageOf(appLibrary)}`, '
      'its modules, and what they import from other packages:\n'
      '$listing\n'
      'Dispatching an unhandled message throws HandlerNotRegisteredError at '
      'runtime, so chassis fails the build instead. Fix: annotate a handler '
      'with @chassisHandler and rerun build_runner. If the message lives in '
      "another package, declare that package's @chassisModule class in "
      '@ChassisApp(modules: [...]). To opt out while the handler is being '
      'written, annotate the message with @unhandledMessage.',
      element: appLibrary,
    );
  }

  // --- Discovery ---

  /// Walks the import graph from [roots] — libraries of one package — and
  /// collects:
  ///
  /// - `handlers`: `@chassisHandler` classes in the roots' own package;
  /// - `messages`: concrete `Command`/`ReadQuery`/`WatchQuery` subclasses,
  ///   both in-package and in the export closure of directly imported
  ///   foreign libraries (anything the package's own code can name);
  /// - `foreignHandlers`: `@chassisHandler` classes found outside the
  ///   package (candidates for the missing-module warning).
  ///
  /// The app passes every library under its `lib/`, so nothing in its
  /// package depends on being imported; a module passes its declaring
  /// library alone, since another package's files cannot be listed.
  ///
  /// In-package libraries are traversed through imports and exports. A
  /// foreign library is scanned and traversed through its exports only (its
  /// public API); its imports are never followed. `dart:` libraries are
  /// skipped. Deterministic order (library URI, then class name).
  _LibraryScan _scan(List<LibraryElement> roots) {
    final package = _packageOf(roots.first);

    final visited = <Uri>{};
    final queue = <LibraryElement>[...roots];
    final handlers = <ClassElement>[];
    final messages = <ClassElement>[];
    final foreignHandlers = <ClassElement>[];

    bool inPackage(Uri uri) =>
        (uri.scheme == 'package' || uri.scheme == 'asset') &&
        uri.pathSegments.first == package;

    while (queue.isNotEmpty) {
      final lib = queue.removeLast();
      if (!visited.add(lib.uri)) continue;
      if (lib.uri.scheme == 'dart') continue;

      final isOwn = inPackage(lib.uri);

      for (final cls in lib.classes) {
        if (_handlerChecker.hasAnnotationOfExact(
          cls,
          throwOnUnresolved: isOwn,
        )) {
          (isOwn ? handlers : foreignHandlers).add(cls);
        }
        if (!cls.isAbstract && _isMessageClass(cls)) {
          messages.add(cls);
        }
      }

      for (final fragment in lib.fragments) {
        if (isOwn) {
          for (final imported in fragment.importedLibraries) {
            queue.add(imported);
          }
        }
        for (final export in fragment.libraryExports) {
          final exported = export.exportedLibrary;
          if (exported != null) queue.add(exported);
        }
      }
    }

    int byUriThenName(ClassElement a, ClassElement b) {
      final byUri = a.library.uri.toString().compareTo(
        b.library.uri.toString(),
      );
      return byUri != 0 ? byUri : a.name!.compareTo(b.name!);
    }

    handlers.sort(byUriThenName);
    messages.sort(byUriThenName);
    foreignHandlers.sort(byUriThenName);
    return _LibraryScan(
      handlers: handlers,
      messages: messages,
      foreignHandlers: foreignHandlers,
    );
  }

  /// Whether [cls] is a chassis message class (`Command`, `ReadQuery`, or
  /// `WatchQuery` subclass).
  bool _isMessageClass(ClassElement cls) {
    for (final supertype in cls.allSupertypes) {
      final name = supertype.element.name;
      if (name != 'Command' && name != 'ReadQuery' && name != 'WatchQuery') {
        continue;
      }
      final uri = supertype.element.library.uri;
      if (uri.scheme == 'package' && uri.pathSegments.first == 'chassis') {
        return true;
      }
    }
    return false;
  }

  // --- Handler analysis ---

  List<_Operation> _toOperations(Element owner, List<ClassElement> handlers) {
    final operations = <_Operation>[];
    final byMessage = <String, _Operation>{};

    for (final handler in handlers) {
      final op = _analyzeHandler(handler);

      final key = _elementKey(op.messageType.element);
      final clash = byMessage[key];
      if (clash != null) {
        throw InvalidGenerationSourceError(
          'Both ${clash.handlerDescription} and ${op.handlerDescription} '
          'handle ${op.messageType.element.name}. Each command/query type '
          'must have exactly one handler.',
          element: owner,
        );
      }
      byMessage[key] = op;
      operations.add(op);
    }
    return operations;
  }

  _Operation _analyzeHandler(ClassElement handler) {
    if (handler.isPrivate) {
      throw InvalidGenerationSourceError(
        '${handler.name} is annotated with @chassisHandler but is private. '
        'The generated mediator instantiates handlers from another file, so '
        'handler classes must be public.',
        element: handler,
      );
    }
    // Identify which handler interfaces are implemented. One handler = one
    // operation: implementing two interfaces is refused, not silently
    // truncated. (ReadHandler + WatchHandler is already impossible: both
    // implement the sealed QueryHandler with incompatible type arguments.)
    final handlerInterfaces = <String, InterfaceType>{};
    for (final supertype in handler.allSupertypes) {
      final name = supertype.element.name;
      final uri = supertype.element.library.uri;
      final isChassis =
          uri.scheme == 'package' && uri.pathSegments.first == 'chassis';
      if (isChassis &&
          (name == 'CommandHandler' ||
              name == 'ReadHandler' ||
              name == 'WatchHandler')) {
        handlerInterfaces[name!] = supertype;
      }
    }
    if (handlerInterfaces.isEmpty) {
      throw InvalidGenerationSourceError(
        '${handler.name} is annotated with @chassisHandler but implements '
        'none of CommandHandler, ReadHandler, or WatchHandler.',
        element: handler,
      );
    }
    if (handlerInterfaces.length > 1) {
      throw InvalidGenerationSourceError(
        '${handler.name} implements both '
        '${handlerInterfaces.keys.join(' and ')}. One handler class handles '
        'exactly one operation — split it into two handler classes.',
        element: handler,
      );
    }
    final handlerInterface = handlerInterfaces.values.single;

    final typeArguments = handlerInterface.typeArguments;
    final messageType = typeArguments[0];
    if (messageType is! InterfaceType) {
      throw InvalidGenerationSourceError(
        '${handler.name} implements ${handlerInterface.element.name} with '
        'a non-class message type ($messageType).',
        element: handler,
      );
    }

    final kind = switch (handlerInterface.element.name) {
      'CommandHandler' => _OperationKind.command,
      'ReadHandler' => _OperationKind.read,
      _ => _OperationKind.watch,
    };

    if (handler.typeParameters.isNotEmpty) {
      throw InvalidGenerationSourceError(
        '${handler.name} is generic. The generator instantiates handlers '
        'concretely, so a @chassisHandler class cannot declare type '
        'parameters.',
        element: handler,
      );
    }

    // Handler constructor → dependencies.
    final handlerConstructor = handler.constructors
        .where((c) => c.name == 'new' && !c.isFactory)
        .firstOrNull;
    if (handlerConstructor == null) {
      throw InvalidGenerationSourceError(
        '${handler.name} is annotated with @chassisHandler but has no '
        'unnamed generative constructor. The generator instantiates handlers '
        'by calling their constructor with the dependencies it requires.',
        element: handler,
      );
    }
    for (final param in handlerConstructor.formalParameters) {
      final what = "${handler.name}'s constructor parameter `${param.name}`";
      _rejectUnsupportedType(param.type, handler, what);
      _rejectPrivateType(param.type, handler, what);
      _rejectMediatorDependency(param, handler);
    }
    final dependencies = [
      for (final param in handlerConstructor.formalParameters)
        _Dependency(
          param.type,
          handler: handler,
          name: param.name!,
          isNamed: param.isNamed,
        ),
    ];
    _rejectSameTypeTwice(handler, dependencies);

    final messageElement = messageType.element;
    if (messageElement is! ClassElement) {
      throw InvalidGenerationSourceError(
        '${handler.name}: message type ${messageElement.name} is not a '
        'class.',
        element: handler,
      );
    }
    if (messageElement.typeParameters.isNotEmpty) {
      throw InvalidGenerationSourceError(
        '${messageElement.name} (handled by ${handler.name}) is generic. '
        'Mediator dispatch is keyed by the exact runtime type of the '
        'message, which type arguments would make ambiguous — declare one '
        'concrete message class per operation instead.',
        element: messageElement,
      );
    }

    return _Operation(
      handler: handler,
      kind: kind,
      messageType: messageType,
      dependencies: dependencies,
    );
  }

  /// Rejects a constructor taking the same type twice, unless the type is
  /// identified by name (see [_mediatorParameters]): the generated mediator
  /// holds one instance per type, so both parameters would silently receive
  /// the same object.
  void _rejectSameTypeTwice(
    ClassElement handler,
    List<_Dependency> dependencies,
  ) {
    final seen = <DartType, _Dependency>{};
    for (final dep in dependencies) {
      if (dep.isIdentifiedByName) continue;
      final first = seen[dep.type];
      if (first == null) {
        seen[dep.type] = dep;
        continue;
      }
      throw InvalidGenerationSourceError(
        "${handler.name}'s constructor takes `${first.name}` and "
        '`${dep.name}`, both typed `${dep.type}`. The generated mediator '
        'provides one instance per type, so both would receive the same '
        'object. Give each role its own type.',
        element: handler,
      );
    }
  }

  /// Rejects handler dependencies that would let the handler dispatch — the
  /// `Mediator` itself, a subclass, or anything from a generated
  /// `.chassis.dart` library.
  ///
  /// Handlers must not dispatch commands or queries: handler-to-handler
  /// dispatch hides the dependency graph from constructor signatures and
  /// re-enters the middleware chain, and the mediator does not exist yet
  /// when the generated constructor instantiates its handlers.
  void _rejectMediatorDependency(
    FormalParameterElement param,
    ClassElement handler,
  ) {
    final type = param.type;
    if (type is! InterfaceType) return;
    final uri = type.element.library.uri;
    if (!_mediatorChecker.isAssignableFromType(type) &&
        !uri.path.endsWith('.chassis.dart')) {
      return;
    }
    throw InvalidGenerationSourceError(
      "${handler.name}'s constructor parameter `${param.name}` is typed "
      '`${type.element.name}`, which would let the handler dispatch through '
      'the mediator. Handlers must not dispatch commands or queries: model '
      'the whole flow as one command whose handler composes the '
      'repositories it needs, and share logic between handlers through an '
      'injected service.',
      element: handler,
    );
  }

  /// Rejects function and record types (including nested in type arguments):
  /// the generated mediator cannot reliably reference them.
  void _rejectUnsupportedType(DartType type, Element element, String what) {
    if (type is FunctionType || type is RecordType) {
      final kind = type is FunctionType ? 'function' : 'record';
      throw InvalidGenerationSourceError(
        '$what has a $kind type (`$type`), which the generator cannot '
        'reference in generated code. Wrap it in a class.',
        element: element,
      );
    }
    if (type is InterfaceType) {
      for (final argument in type.typeArguments) {
        _rejectUnsupportedType(argument, element, what);
      }
    }
  }

  /// Rejects private types (including nested in type arguments): the
  /// generated mediator declares dependencies as constructor parameters in
  /// another library, where a private type cannot be referenced.
  void _rejectPrivateType(DartType type, Element element, String what) {
    final name = type.element?.name;
    if (name != null && name.startsWith('_')) {
      throw InvalidGenerationSourceError(
        '$what has the private type `$name` '
        '(${type.element?.library?.uri}). The generated mediator declares '
        'this dependency as a constructor parameter in another library, '
        'where a private type cannot be referenced. Make the type public or '
        'wrap it in a public class.',
        element: element,
      );
    }
    if (type is InterfaceType) {
      for (final argument in type.typeArguments) {
        _rejectPrivateType(argument, element, what);
      }
    }
  }

  static String _packageOf(LibraryElement library) {
    final uri = library.uri;
    if (uri.scheme != 'package' && uri.scheme != 'asset') {
      throw InvalidGenerationSourceError(
        'Cannot determine the package of library $uri.',
        element: library,
      );
    }
    return uri.pathSegments.first;
  }

  static String _elementKey(Element? element) =>
      '${element?.library?.uri}#${element?.name}';

  // --- Type references ---

  Reference _referType(DartType type) {
    var uri = type.element?.library?.uri.toString();

    // dart:core is imported by default.
    if (uri != null && uri.startsWith('dart:core')) {
      uri = null;
    }

    // Normalize dart: URIs to remove part file paths
    // e.g., 'dart:ui/painting.dart' -> 'dart:ui'
    if (uri != null && uri.startsWith('dart:')) {
      final slashIndex = uri.indexOf('/');
      if (slashIndex != -1) {
        uri = uri.substring(0, slashIndex);
      }
    }

    if (type is InterfaceType && type.typeArguments.isNotEmpty) {
      return TypeReference(
        (t) => t
          ..symbol = type.element.name
          ..url = uri
          ..isNullable = type.nullabilitySuffix == NullabilitySuffix.question
          ..types.addAll(type.typeArguments.map(_referType)),
      );
    }

    if (type is VoidType) return refer('void');
    if (type is DynamicType) return refer('dynamic');

    final name = type.getDisplayString();
    return TypeReference(
      (t) => t
        ..symbol = type.nullabilitySuffix == NullabilitySuffix.question
            ? name.substring(0, name.length - 1)
            : name
        ..url = uri
        ..isNullable = type.nullabilitySuffix == NullabilitySuffix.question,
    );
  }
}

enum _OperationKind { command, read, watch }

/// Everything the import-graph walk found from one root library.
class _LibraryScan {
  _LibraryScan({
    required this.handlers,
    required this.messages,
    required this.foreignHandlers,
  });

  /// `@chassisHandler` classes of the root library's own package.
  final List<ClassElement> handlers;

  /// Concrete message classes (in-package, plus the public API of directly
  /// imported foreign libraries).
  final List<ClassElement> messages;

  /// `@chassisHandler` classes found outside the root library's package.
  final List<ClassElement> foreignHandlers;
}

/// A constructor dependency of a handler.
class _Dependency {
  _Dependency(
    this.type, {
    required this.handler,
    required this.name,
    required this.isNamed,
  });

  final DartType type;

  /// The handler whose constructor declares this dependency.
  final ClassElement handler;

  /// The handler constructor's own parameter name, used to pass the
  /// dependency back as a named argument when [isNamed] is true.
  final String name;
  final bool isNamed;

  /// The mediator constructor's parameter name for this dependency,
  /// assigned by `_mediatorParameters` and shared across handlers.
  late String paramName;

  /// Whether the parameter name, not the type alone, says what this
  /// dependency is: `dart:core` types (`String`, `int`, `List<...>`, ...)
  /// and types without a declaration (`dynamic`).
  bool get isIdentifiedByName {
    final uri = type.element?.library?.uri;
    return uri == null || (uri.isScheme('dart') && uri.path == 'core');
  }

  /// [name] as the mediator can expose it: a named parameter of another
  /// library cannot be private.
  String get publicName => name.replaceFirst(RegExp('^_+'), '');

  /// The parameter name derived from the type, for dependencies identified
  /// by type.
  String get typeParamName {
    final name = type.element?.name ?? 'dependency';
    return name[0].toLowerCase() + name.substring(1);
  }
}

/// One handler registration derived from a `@chassisHandler` class.
class _Operation {
  _Operation({
    required this.handler,
    required this.kind,
    required this.messageType,
    required this.dependencies,
  });

  final ClassElement handler;
  final _OperationKind kind;
  final InterfaceType messageType;
  final List<_Dependency> dependencies;

  String get handlerDescription => '${handler.name} (${handler.library.uri})';
}
