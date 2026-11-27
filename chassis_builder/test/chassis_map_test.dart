import 'dart:convert';
import 'dart:io';

import 'package:build/build.dart';
import 'package:build_test/build_test.dart';
import 'package:chassis_builder/chassis_builder.dart';
import 'package:test/test.dart';

/// Runs the map builder over in-memory sources and returns the decoded
/// `chassis_map.json` of the root package.
Future<Map<String, Object?>> buildMap(
  Map<String, String> sources, {
  String rootPackage = 'app',
  bool verifyDart = false,
}) async {
  final readerWriter = TestReaderWriter(rootPackage: rootPackage);
  await readerWriter.testing.loadIsolateSources();
  final result = await testBuilder(
    chassisMapBuilder(BuilderOptions.empty),
    sources,
    rootPackage: rootPackage,
    readerWriter: readerWriter,
    flattenOutput: true,
  );
  expect(result.succeeded, isTrue, reason: result.errors.join('\n'));
  if (verifyDart) {
    final generated = result.readerWriter.testing.readString(
      AssetId(rootPackage, 'lib/chassis_map.g.dart'),
    );
    final tmp = Directory.systemTemp.createTempSync('chassis_map_constant');
    try {
      final probe = File('${tmp.path}/probe.dart')
        ..writeAsStringSync(
          "import 'dart:convert';\n$generated\n"
          'void main() => print(jsonEncode(chassisMap));\n',
        );
      final run = await Process.run(Platform.resolvedExecutable, [probe.path]);
      expect(run.exitCode, 0, reason: '${run.stderr}');
      final json = result.readerWriter.testing.readString(
        AssetId(rootPackage, 'chassis_map.json'),
      );
      expect(jsonDecode(run.stdout as String), jsonDecode(json));
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }
  for (final id in result.readerWriter.testing.assets) {
    if (id.package != rootPackage) continue;
    if (!id.path.endsWith('chassis_map.json')) continue;
    return (jsonDecode(result.readerWriter.testing.readString(id)) as Map)
        .cast<String, Object?>();
  }
  fail('chassis_map.json was not generated');
}

/// A stand-in for chassis_flutter's ViewModel: the builder recognizes it by
/// name and package, never by its body.
const chassisFlutterStub = '''
library;
export 'package:chassis/chassis.dart';
class ViewModel<T, E> {
  ViewModel(T initial);
}
''';

const journalSources = {
  'chassis_flutter|lib/chassis_flutter.dart': chassisFlutterStub,
  'app|lib/features/journal/domain/journal_repository.dart': '''
abstract interface class JournalRepository {
  Stream<List<String>> watchToday();
  Future<void> logMeal(String name);
}
''',
  'app|lib/features/journal/infrastructure/drift_journal_repository.dart': '''
import 'package:app/features/journal/domain/journal_repository.dart';
class DriftJournalRepository implements JournalRepository {
  @override
  Stream<List<String>> watchToday() => const Stream.empty();
  @override
  Future<void> logMeal(String name) async {}
}
''',
  'app|lib/features/journal/application/journal_handlers.dart': '''
import 'package:chassis/chassis.dart';
import 'package:app/features/journal/domain/journal_repository.dart';

final class LogMealCommand({required final String name}) extends Command<void>;
final class ArchiveDayCommand() extends Command<void>;
final class WatchDailyJournalQuery() extends WatchQuery<List<String>>;
final class GetDailySummaryQuery() extends ReadQuery<int>;

@chassisHandler
class LogMealHandler({required final JournalRepository repository})
    implements CommandHandler<LogMealCommand, void> {
  @override
  Future<void> run(LogMealCommand command) => repository.logMeal(command.name);
}

@chassisHandler
class WatchDailyJournalHandler({required final JournalRepository repository})
    implements WatchHandler<WatchDailyJournalQuery, List<String>> {
  @override
  Stream<List<String>> watch(WatchDailyJournalQuery query) => repository.watchToday();
}

@chassisHandler
class GetDailySummaryHandler() implements ReadHandler<GetDailySummaryQuery, int> {
  @override
  Future<int> read(GetDailySummaryQuery query) async => 0;
}
''',
  'app|lib/features/journal/presentation/journal_view_model.dart': '''
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:app/features/journal/application/journal_handlers.dart';

class JournalState {}
sealed class JournalEvent {}

class JournalViewModel extends ViewModel<JournalState, JournalEvent> {
  JournalViewModel() : super(JournalState()) {
    final q = WatchDailyJournalQuery();
    q.toString();
  }

  void logMeal(String name) => _send(LogMealCommand(name: name));
  void refresh() {
    final query = GetDailySummaryQuery();
    query.toString();
  }
  void _send(Object message) {}
}
''',
  'app|lib/shared/settings_view_model.dart': '''
import 'package:chassis_flutter/chassis_flutter.dart';
class SettingsViewModel extends ViewModel<int, Never> {
  SettingsViewModel() : super(0);
}
''',
};

void main() {
  group('chassis_map', () {
    late Map<String, Object?> map;
    late List<Map<String, Object?>> nodes;
    late List<Map<String, Object?>> edges;

    setUpAll(() async {
      map = await buildMap(journalSources, verifyDart: true);
      nodes = (map['nodes'] as List).cast<Map<String, Object?>>();
      edges = (map['edges'] as List).cast<Map<String, Object?>>();
    });

    Map<String, Object?> node(String id) => nodes.firstWhere(
      (n) => n['id'] == id,
      orElse: () => fail('no node $id'),
    );
    bool hasEdge(String from, String to, String kind) => edges.any(
      (e) => e['from'] == from && e['to'] == to && e['kind'] == kind,
    );

    test('declares the format, version, and package', () {
      expect(map['format'], 'chassis-map');
      expect(map['version'], chassisMapFormatVersion);
      expect(map['package'], 'app');
    });

    test(
      'the importable constant preserves dollar signs in source names',
      () async {
        await buildMap({
          'chassis_flutter|lib/chassis_flutter.dart': chassisFlutterStub,
          r'app|lib/cash$view_model.dart': r'''
import 'package:chassis_flutter/chassis_flutter.dart';
class Cash$ViewModel extends ViewModel<int, Never> {
  Cash$ViewModel() : super(0);
}
''',
        }, verifyDart: true);
      },
    );

    test('finds ViewModels with their state and event types', () {
      final vm = node('vm:JournalViewModel');
      expect(vm['kind'], 'viewModel');
      expect(vm['stateType'], 'JournalState');
      expect(vm['eventType'], 'JournalEvent');
      expect(vm['feature'], 'journal');
      expect(vm['source'], {
        'file': 'lib/features/journal/presentation/journal_view_model.dart',
        'line': 7,
      });
      final settings = node('vm:SettingsViewModel');
      expect(settings['stateType'], 'int');
      expect(settings.containsKey('feature'), isFalse);
    });

    test('finds messages by kind with their result types', () {
      expect(node('msg:LogMealCommand')['kind'], 'command');
      expect(node('msg:LogMealCommand')['resultType'], 'void');
      expect(node('msg:WatchDailyJournalQuery')['kind'], 'watchQuery');
      expect(node('msg:WatchDailyJournalQuery')['resultType'], 'List<String>');
      expect(node('msg:GetDailySummaryQuery')['kind'], 'readQuery');
      expect(node('msg:ArchiveDayCommand')['kind'], 'command');
    });

    test('links ViewModels to every message they construct', () {
      expect(
        hasEdge(
          'vm:JournalViewModel',
          'msg:WatchDailyJournalQuery',
          'dispatches',
        ),
        isTrue,
      );
      expect(
        hasEdge('vm:JournalViewModel', 'msg:LogMealCommand', 'dispatches'),
        isTrue,
      );
      expect(
        hasEdge(
          'vm:JournalViewModel',
          'msg:GetDailySummaryQuery',
          'dispatches',
        ),
        isTrue,
      );
      // Never constructed by a ViewModel: a dead-code candidate on the map.
      expect(edges.any((e) => e['to'] == 'msg:ArchiveDayCommand'), isFalse);
    });

    test('links messages to handlers and handlers to ports', () {
      expect(node('handler:LogMealHandler')['kind'], 'handler');
      expect(
        hasEdge('msg:LogMealCommand', 'handler:LogMealHandler', 'handledBy'),
        isTrue,
      );
      expect(
        hasEdge(
          'msg:WatchDailyJournalQuery',
          'handler:WatchDailyJournalHandler',
          'handledBy',
        ),
        isTrue,
      );
      expect(
        hasEdge(
          'msg:GetDailySummaryQuery',
          'handler:GetDailySummaryHandler',
          'handledBy',
        ),
        isTrue,
      );
      expect(node('port:JournalRepository')['kind'], 'port');
      expect(node('port:JournalRepository')['feature'], 'journal');
      expect(
        hasEdge(
          'handler:LogMealHandler',
          'port:JournalRepository',
          'dependsOn',
        ),
        isTrue,
      );
      expect(
        hasEdge(
          'handler:WatchDailyJournalHandler',
          'port:JournalRepository',
          'dependsOn',
        ),
        isTrue,
      );
    });

    test('finds implementations of ports', () {
      expect(node('impl:DriftJournalRepository')['kind'], 'implementation');
      expect(
        hasEdge(
          'port:JournalRepository',
          'impl:DriftJournalRepository',
          'implementedBy',
        ),
        isTrue,
      );
    });

    test('is deterministic: sorted nodes and edges', () {
      final ids = nodes.map((n) => n['id'] as String).toList();
      expect(ids, [...ids]..sort());
      final keys = edges
          .map((e) => '${e['from']}|${e['to']}|${e['kind']}')
          .toList();
      expect(keys, [...keys]..sort());
    });
  });

  test('follows imports into a sibling domain package', () async {
    final map = await buildMap({
      'chassis_flutter|lib/chassis_flutter.dart': chassisFlutterStub,
      'domain|lib/domain.dart': '''
library;
export 'src/journal.dart';
''',
      'domain|lib/src/journal.dart': '''
import 'package:chassis/chassis.dart';
abstract interface class IJournalRepository {
  Future<void> logMeal(String name);
}
final class LogMealCommand({required final String name}) extends Command<void>;
@chassisHandler
class LogMealHandler({required final IJournalRepository repository})
    implements CommandHandler<LogMealCommand, void> {
  @override
  Future<void> run(LogMealCommand command) => repository.logMeal(command.name);
}
''',
      'app|lib/features/journal/journal_view_model.dart': '''
import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:domain/domain.dart';
class JournalViewModel extends ViewModel<int, Never> {
  JournalViewModel() : super(0);
  void logMeal(String name) => LogMealCommand(name: name).toString();
}
''',
      'app|lib/features/journal/data/firestore_journal_repository.dart': '''
import 'package:domain/domain.dart';
class FirestoreJournalRepository implements IJournalRepository {
  @override
  Future<void> logMeal(String name) async {}
}
''',
    });
    final nodes = (map['nodes'] as List).cast<Map<String, Object?>>();
    final edges = (map['edges'] as List).cast<Map<String, Object?>>();
    Map<String, Object?> node(String id) =>
        nodes.firstWhere((n) => n['id'] == id, orElse: () => fail('no $id'));
    bool hasEdge(String from, String to, String kind) => edges.any(
      (e) => e['from'] == from && e['to'] == to && e['kind'] == kind,
    );
    expect(node('msg:LogMealCommand')['source'], {
      'file': 'package:domain/src/journal.dart',
    });
    expect(node('handler:LogMealHandler')['kind'], 'handler');
    expect(node('port:IJournalRepository')['source'], {
      'file': 'package:domain/src/journal.dart',
    });
    expect(node('impl:FirestoreJournalRepository')['source'], {
      'file': 'lib/features/journal/data/firestore_journal_repository.dart',
      'line': 2,
    });
    expect(
      hasEdge('vm:JournalViewModel', 'msg:LogMealCommand', 'dispatches'),
      isTrue,
    );
    expect(
      hasEdge('msg:LogMealCommand', 'handler:LogMealHandler', 'handledBy'),
      isTrue,
    );
    expect(
      hasEdge('handler:LogMealHandler', 'port:IJournalRepository', 'dependsOn'),
      isTrue,
    );
    expect(
      hasEdge(
        'port:IJournalRepository',
        'impl:FirestoreJournalRepository',
        'implementedBy',
      ),
      isTrue,
    );
  });

  test('a package without chassis code yields an empty map', () async {
    final map = await buildMap({'app|lib/main.dart': 'void main() {}'});
    expect(map['nodes'], isEmpty);
    expect(map['edges'], isEmpty);
  });
}
