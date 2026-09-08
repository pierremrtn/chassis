import 'dart:async';
import 'dart:convert';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:build/build.dart';
import 'package:glob/glob.dart';
import 'package:source_gen/source_gen.dart';

/// Version of the map format written by [ChassisMapBuilder] (see
/// `MAP_FORMAT.md`).
const int chassisMapFormatVersion = 1;

const _handlerChecker = TypeChecker.typeNamedLiterally(
  'ChassisHandler',
  inPackage: 'chassis',
);

/// Builds the static architectural map of a package — `chassis_map.json`
/// at the package root — for the chassis viewer.
///
/// Opt-in (`auto_apply: none`): enable it in the app's `build.yaml`:
///
/// ```yaml
/// targets:
///   $default:
///     builders:
///       chassis_builder:chassis_map:
///         enabled: true
/// ```
///
/// The map is derived from the code, not declared: every `lib/**.dart`
/// library is scanned for
///
/// - ViewModels (`ViewModel<State, Event>` subclasses from chassis_flutter)
///   with their state/event types, and the messages they construct —
///   constructing a `Command`/`ReadQuery`/`WatchQuery` inside a ViewModel
///   body is the `dispatches` edge, whatever the call site looks like;
/// - messages (concrete `Command`/`ReadQuery`/`WatchQuery` classes) with
///   their result type;
/// - handlers (`@chassisHandler`) with the message they handle
///   (`handledBy`) and their constructor dependencies (`dependsOn` → ports);
/// - implementations: classes of the package implementing a port
///   (`implementedBy`).
///
/// Every node carries its source (`lib/...` + line) and a `feature` when
/// the file lives under `lib/features/<feature>/` (or `modules/`). Edges
/// have no provenance here: the viewer marks them `inferred`, and
/// `confirmed` once observed at runtime. The output is deterministic
/// (sorted), so it can be committed and diffed like generated code.
class ChassisMapBuilder implements Builder {
  const ChassisMapBuilder();

  @override
  Map<String, List<String>> get buildExtensions => const {
    r'$package$': ['chassis_map.json'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    final package = buildStep.inputId.package;
    final scan = _MapScan(package);
    final assets = await buildStep.findAssets(Glob('lib/**.dart')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final own = <LibraryElement>[];
    for (final asset in assets) {
      if (asset.path.endsWith('.g.dart') ||
          asset.path.endsWith('.freezed.dart')) {
        continue;
      }
      if (!await buildStep.resolver.isLibrary(asset)) continue;
      final LibraryElement library;
      try {
        library = await buildStep.resolver.libraryFor(asset);
      } on NonLibraryAssetException {
        continue;
      }
      own.add(library);
      await scan.scanLibrary(library, buildStep.resolver, asset.path);
    }
    // Messages, handlers, and ports often live in a sibling package (a
    // `domain` package declared as a chassis module): follow the imports of
    // this package's libraries into foreign libraries and their export
    // closure, like the mediator generator does.
    await scan.scanForeignLibraries(own, buildStep.resolver);
    final map = scan.toJson();
    await buildStep.writeAsString(
      AssetId(package, 'chassis_map.json'),
      '${const JsonEncoder.withIndent('  ').convert(map)}\n',
    );
  }
}

// ── Scan ─────────────────────────────────────────────────────────────────

enum _MessageKind { command, readQuery, watchQuery }

class _Node {
  _Node({
    required this.id,
    required this.kind,
    required this.name,
    this.feature,
    this.stateType,
    this.eventType,
    this.resultType,
    this.file,
    this.line,
  });

  final String id;
  final String kind;
  final String name;
  final String? feature;
  final String? stateType;
  final String? eventType;
  final String? resultType;
  final String? file;
  final int? line;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'name': name,
    if (feature != null) 'feature': feature,
    if (stateType != null) 'stateType': stateType,
    if (eventType != null) 'eventType': eventType,
    if (resultType != null) 'resultType': resultType,
    if (file != null) 'source': {'file': file, if (line != null) 'line': line},
  };
}

class _MapScan {
  _MapScan(this.package);

  final String package;
  final Map<String, _Node> nodes = {};
  final Set<String> edges = {}; // "from|to|kind"

  /// Port element key → node id, for the implementation pass.
  final Map<String, InterfaceElement> ports = {};
  final List<ClassElement> candidates = [];

  static const Set<String> _messageBases = {
    'Command',
    'ReadQuery',
    'WatchQuery',
  };

  bool _isFromPackage(Element element, String pkg) {
    final uri = element.library?.uri;
    return uri != null &&
        (uri.scheme == 'package' || uri.scheme == 'asset') &&
        uri.pathSegments.isNotEmpty &&
        uri.pathSegments.first == pkg;
  }

  /// The chassis message supertype of [cls], if any, with its result type.
  (_MessageKind, DartType)? _messageOf(InterfaceElement cls) {
    for (final supertype in cls.allSupertypes) {
      final name = supertype.element.name;
      if (name == null || !_messageBases.contains(name)) continue;
      if (!_isFromPackage(supertype.element, 'chassis')) continue;
      final result = supertype.typeArguments.isEmpty
          ? null
          : supertype.typeArguments.first;
      final kind = switch (name) {
        'Command' => _MessageKind.command,
        'ReadQuery' => _MessageKind.readQuery,
        _ => _MessageKind.watchQuery,
      };
      return (kind, result ?? cls.thisType);
    }
    return null;
  }

  /// The `ViewModel<State, Event>` supertype of [cls], if any.
  InterfaceType? _viewModelOf(ClassElement cls) {
    for (final supertype in cls.allSupertypes) {
      if (supertype.element.name == 'ViewModel' &&
          _isFromPackage(supertype.element, 'chassis_flutter')) {
        return supertype;
      }
    }
    return null;
  }

  static String? _featureOf(String path) {
    final m = RegExp(r'^lib/(?:features?|modules?)/([^/]+)/').firstMatch(path);
    return m?.group(1);
  }

  int? _lineOf(Element element) {
    final fragment = element.firstFragment;
    final offset = fragment.nameOffset;
    if (offset == null) return null;
    return fragment.libraryFragment?.lineInfo.getLocation(offset).lineNumber;
  }

  String _typeName(DartType type) =>
      type.getDisplayString().replaceAll('*', '');

  void _node(_Node node) => nodes.putIfAbsent(node.id, () => node);

  void _edge(String from, String to, String kind) =>
      edges.add('$from|$to|$kind');

  /// Packages whose libraries are never worth walking for chassis classes.
  static bool _skipForeign(Uri uri) {
    if (uri.scheme == 'dart') return true;
    final first = uri.pathSegments.isEmpty ? '' : uri.pathSegments.first;
    return first == 'flutter' ||
        first == 'flutter_test' ||
        first == 'flutter_localizations' ||
        first == 'chassis' ||
        first == 'chassis_flutter' ||
        first == 'meta' ||
        first == 'collection';
  }

  /// Walks the foreign libraries imported by [own] (and their export
  /// closure) for messages, handlers, ports, and ViewModels declared in
  /// other packages. Their `source` is the library URI.
  Future<void> scanForeignLibraries(
    List<LibraryElement> own,
    Resolver resolver,
  ) async {
    final visited = <Uri>{for (final lib in own) lib.uri};
    final queue = <LibraryElement>[];
    for (final lib in own) {
      for (final fragment in lib.fragments) {
        for (final imported in fragment.importedLibraries) {
          if (!_isFromPackage2(imported.uri, package) &&
              !_skipForeign(imported.uri)) {
            queue.add(imported);
          }
        }
      }
    }
    while (queue.isNotEmpty) {
      final lib = queue.removeLast();
      if (!visited.add(lib.uri)) continue;
      if (_skipForeign(lib.uri)) continue;
      await scanLibrary(lib, resolver, null);
      for (final fragment in lib.fragments) {
        for (final export in fragment.libraryExports) {
          final exported = export.exportedLibrary;
          if (exported != null && !visited.contains(exported.uri)) {
            queue.add(exported);
          }
        }
      }
    }
  }

  static bool _isFromPackage2(Uri uri, String pkg) =>
      (uri.scheme == 'package' || uri.scheme == 'asset') &&
      uri.pathSegments.isNotEmpty &&
      uri.pathSegments.first == pkg;

  /// Scans one library. [path] is the `lib/...` path for libraries of this
  /// package, null for foreign libraries (their URI becomes the source).
  Future<void> scanLibrary(
    LibraryElement library,
    Resolver resolver,
    String? path,
  ) async {
    final feature = path == null ? null : _featureOf(path);
    final source = path ?? library.uri.toString();
    for (final cls in library.classes) {
      candidates.add(cls);
      final name = cls.name;
      if (name == null) continue;

      // Messages.
      final message = _messageOf(cls);
      if (message != null && !cls.isAbstract) {
        final (kind, result) = message;
        _node(
          _Node(
            id: 'msg:$name',
            kind: kind.name,
            name: name,
            feature: feature,
            resultType: _typeName(result),
            file: source,
            line: path == null ? null : _lineOf(cls),
          ),
        );
        continue;
      }

      // Handlers.
      if (_handlerChecker.hasAnnotationOfExact(cls)) {
        _scanHandler(cls, source, feature, own: path != null);
        continue;
      }

      // ViewModels.
      final vm = _viewModelOf(cls);
      if (vm != null && !cls.isAbstract) {
        final args = vm.typeArguments;
        _node(
          _Node(
            id: 'vm:$name',
            kind: 'viewModel',
            name: name,
            feature: feature,
            stateType: args.isNotEmpty ? _typeName(args[0]) : null,
            eventType: args.length > 1 ? _typeName(args[1]) : null,
            file: source,
            line: path == null ? null : _lineOf(cls),
          ),
        );
        await _scanDispatches(cls, resolver);
      }
    }
  }

  void _scanHandler(
    ClassElement handler,
    String path,
    String? feature, {
    required bool own,
  }) {
    final name = handler.name!;
    InterfaceType? handlerInterface;
    for (final supertype in handler.allSupertypes) {
      final n = supertype.element.name;
      if ((n == 'CommandHandler' ||
              n == 'ReadHandler' ||
              n == 'WatchHandler') &&
          _isFromPackage(supertype.element, 'chassis')) {
        handlerInterface = supertype;
        break;
      }
    }
    _node(
      _Node(
        id: 'handler:$name',
        kind: 'handler',
        name: name,
        feature: feature,
        file: path,
        line: own ? _lineOf(handler) : null,
      ),
    );
    if (handlerInterface != null && handlerInterface.typeArguments.isNotEmpty) {
      final messageType = handlerInterface.typeArguments.first;
      final messageElement = messageType.element;
      if (messageElement != null && messageElement.name != null) {
        final messageName = messageElement.name!;
        final known = messageElement is InterfaceElement
            ? _messageOf(messageElement)
            : null;
        // The message may live in another package: declare it from here.
        _node(
          _Node(
            id: 'msg:$messageName',
            kind: (known?.$1 ?? _MessageKind.command).name,
            name: messageName,
            feature: feature,
            resultType: known == null ? null : _typeName(known.$2),
            file: _isFromPackage(messageElement, package)
                ? null
                : messageElement.library?.uri.toString(),
            line: null,
          ),
        );
        _edge('msg:$messageName', 'handler:$name', 'handledBy');
      }
    }
    // Dependencies → ports.
    final constructor = handler.constructors
        .where((c) => c.name == 'new' && !c.isFactory)
        .firstOrNull;
    if (constructor == null) return;
    for (final param in constructor.formalParameters) {
      final type = param.type;
      if (type is! InterfaceType) continue;
      final element = type.element;
      final portName = element.name;
      if (portName == null) continue;
      final portId = 'port:$portName';
      _node(
        _Node(
          id: portId,
          kind: 'port',
          name: portName,
          feature: _isFromPackage(element, package)
              ? _featureOf(_relativePathOf(element))
              : null,
          file: _isFromPackage(element, package)
              ? _relativePathOf(element)
              : element.library.uri.toString(),
          line: _isFromPackage(element, package) ? _lineOf(element) : null,
        ),
      );
      ports['$portName|${element.library.uri}'] = element;
      _edge('handler:$name', portId, 'dependsOn');
    }
  }

  /// `lib/...` path of an element of this package.
  String _relativePathOf(Element element) {
    final uri = element.library?.uri;
    if (uri == null) return '';
    if (uri.scheme == 'asset') {
      // asset:pkg/lib/foo.dart → lib/foo.dart
      return uri.pathSegments.skip(1).join('/');
    }
    // package:pkg/foo.dart → lib/foo.dart
    return 'lib/${uri.pathSegments.skip(1).join('/')}';
  }

  /// Finds the messages a ViewModel constructs anywhere in its body.
  Future<void> _scanDispatches(ClassElement vm, Resolver resolver) async {
    final node = await resolver.astNodeFor(vm.firstFragment, resolve: true);
    if (node is! ClassDeclaration) return;
    final visitor = _MessageConstructionVisitor(this);
    node.accept(visitor);
    for (final entry in visitor.found.entries) {
      final messageName = entry.key;
      final element = entry.value;
      // The message may be declared in a package the foreign walk does not
      // reach: declare it from its element.
      final known = _messageOf(element);
      if (known != null) {
        _node(
          _Node(
            id: 'msg:$messageName',
            kind: known.$1.name,
            name: messageName,
            resultType: _typeName(known.$2),
            file: _isFromPackage(element, package)
                ? _relativePathOf(element)
                : element.library.uri.toString(),
            line: _isFromPackage(element, package) ? _lineOf(element) : null,
          ),
        );
      }
      _edge('vm:${vm.name}', 'msg:$messageName', 'dispatches');
    }
  }

  /// Second pass: classes of the package implementing a port.
  void resolveImplementations() {
    if (ports.isEmpty) return;
    for (final cls in candidates) {
      if (cls.isAbstract || cls.name == null) continue;
      if (nodes.containsKey('handler:${cls.name}') ||
          nodes.containsKey('vm:${cls.name}') ||
          nodes.containsKey('msg:${cls.name}')) {
        continue;
      }
      for (final supertype in cls.allSupertypes) {
        final key =
            '${supertype.element.name}|${supertype.element.library.uri}';
        if (!ports.containsKey(key)) continue;
        final name = cls.name!;
        _node(
          _Node(
            id: 'impl:$name',
            kind: 'implementation',
            name: name,
            feature: _featureOf(_relativePathOf(cls)),
            file: _relativePathOf(cls),
            line: _lineOf(cls),
          ),
        );
        _edge('port:${supertype.element.name}', 'impl:$name', 'implementedBy');
      }
    }
  }

  Map<String, Object?> toJson() {
    resolveImplementations();
    // Drop edges whose ends are unknown (defensive).
    final edgeList = <Map<String, String>>[];
    for (final e in edges) {
      final [from, to, kind] = e.split('|');
      if (!nodes.containsKey(from) || !nodes.containsKey(to)) continue;
      edgeList.add({'from': from, 'to': to, 'kind': kind});
    }
    edgeList.sort((a, b) {
      final c = a['from']!.compareTo(b['from']!);
      if (c != 0) return c;
      final d = a['to']!.compareTo(b['to']!);
      return d != 0 ? d : a['kind']!.compareTo(b['kind']!);
    });
    final nodeList = nodes.values.toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    return {
      'format': 'chassis-map',
      'version': chassisMapFormatVersion,
      'package': package,
      'nodes': [for (final n in nodeList) n.toJson()],
      'edges': edgeList,
    };
  }
}

/// Collects the names of the chassis messages constructed in a subtree.
class _MessageConstructionVisitor extends RecursiveAstVisitor<void> {
  _MessageConstructionVisitor(this.scan);

  final _MapScan scan;

  /// Message class name → element.
  final Map<String, InterfaceElement> found = {};

  void _consider(DartType? type) {
    if (type is! InterfaceType) return;
    final element = type.element;
    if (element.isPrivate) return;
    if (scan._messageOf(element) == null) return;
    final name = element.name;
    if (name != null) found.putIfAbsent(name, () => element);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _consider(node.staticType);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitDotShorthandConstructorInvocation(
    DotShorthandConstructorInvocation node,
  ) {
    _consider(node.staticType);
    super.visitDotShorthandConstructorInvocation(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // `Message.named(...)` factories / static creators still produce the
    // message type.
    _consider(node.staticType);
    super.visitMethodInvocation(node);
  }
}
