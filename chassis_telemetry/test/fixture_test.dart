// A realistic end-to-end scenario — three ViewModels, every RunPolicy, a
// failure, an optimistic rollback, watches, custom events, a disposal, two
// uncaught errors — recorded through a real Mediator. It doubles as the
// generator of the sample trace the viewer uses in development and CI:
//
//   UPDATE_FIXTURES=1 flutter test test/fixture_test.dart
//
// writes `../chassis_trace/test/fixtures/sample.chassis-trace.json`. Without the variable,
// the test checks the committed fixture still decodes and matches the
// scenario's event sequence (timestamps aside).
import 'dart:async';
import 'dart:io';

import 'package:chassis_flutter/chassis_flutter.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

// ── Domain ───────────────────────────────────────────────────────────────

class const Macros({
  required final double protein,
  required final double carbs,
}) {
  Map<String, Object?> toJson() => {'protein': protein, 'carbs': carbs};
}

class const Meal({
  required final String id,
  required final String name,
  required final int kcal,
  required final Macros macros,
  required final DateTime loggedAt,
}) {
  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'kcal': kcal,
    'macros': macros,
    'loggedAt': loggedAt,
  };
}

class const DailySummary({
  required final int totalKcal,
  required final int goal,
}) {
  Map<String, Object?> toJson() => {'totalKcal': totalKcal, 'goal': goal};
}

class const Food({required final String name, required final int kcalPer100g}) {
  Map<String, Object?> toJson() => {'name': name, 'kcalPer100g': kcalPer100g};
}

class const WeightEntry({
  required final double kg,
  required final DateTime at,
}) {
  Map<String, Object?> toJson() => {'kg': kg, 'at': at};
}

class TimeoutFailure implements Exception {
  @override
  String toString() => 'TimeoutException: summary service did not answer';
}

/// A background sync that fails after everything on screen is gone.
class SyncFailure implements Exception {
  @override
  String toString() =>
      'SyncException: journal sync failed: 503 Service Unavailable';
}

// ── Ports + in-memory implementations ────────────────────────────────────

abstract interface class JournalRepository {
  Stream<List<Meal>> watchToday();
  Future<Meal> logMeal(String name, int kcal);
  Future<void> deleteMeal(String id);
  Future<DailySummary> summary();
}

abstract interface class FoodRepository {
  Future<List<Food>> search(String text);
}

abstract interface class WeightRepository {
  Stream<List<WeightEntry>> watchHistory();
  Future<void> update(double kg);
}

class InMemoryJournalRepository implements JournalRepository {
  final _meals = <Meal>[];
  final _controller = StreamController<List<Meal>>.broadcast();
  int _ids = 0;
  bool failSummary = false;

  @override
  Stream<List<Meal>> watchToday() async* {
    yield List.of(_meals);
    yield* _controller.stream;
  }

  @override
  Future<Meal> logMeal(String name, int kcal) async {
    await Future<void>.delayed(const Duration(milliseconds: 40));
    final meal = Meal(
      id: '8f21-b${_ids++}',
      name: name,
      kcal: kcal,
      macros: const Macros(protein: 18.4, carbs: 9.1),
      loggedAt: DateTime.utc(2026, 8, 21, 19, 2, 11),
    );
    _meals.add(meal);
    _controller.add(List.of(_meals));
    return meal;
  }

  @override
  Future<void> deleteMeal(String id) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (!_meals.any((m) => m.id == id)) {
      throw StateError('journal entry $id was already removed');
    }
    _meals.removeWhere((m) => m.id == id);
    _controller.add(List.of(_meals));
  }

  @override
  Future<DailySummary> summary() async {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    if (failSummary) throw TimeoutFailure();
    return DailySummary(
      totalKcal: _meals.fold(0, (sum, m) => sum + m.kcal),
      goal: 2100,
    );
  }

  Future<void> close() => _controller.close();
}

class FoodApiRepository implements FoodRepository {
  @override
  Future<List<Food>> search(String text) async {
    await Future<void>.delayed(const Duration(milliseconds: 25));
    return [
      for (final food in const [
        Food(name: 'Greek yogurt', kcalPer100g: 59),
        Food(name: 'Granola', kcalPer100g: 471),
        Food(name: 'Grapes', kcalPer100g: 69),
      ])
        if (food.name.toLowerCase().contains(text.toLowerCase())) food,
    ];
  }
}

class InMemoryWeightRepository implements WeightRepository {
  final _history = <WeightEntry>[
    WeightEntry(kg: 74.2, at: DateTime.utc(2026, 8, 20, 7)),
  ];
  final _controller = StreamController<List<WeightEntry>>.broadcast();

  @override
  Stream<List<WeightEntry>> watchHistory() async* {
    yield List.of(_history);
    yield* _controller.stream;
  }

  @override
  Future<void> update(double kg) async {
    await Future<void>.delayed(const Duration(milliseconds: 15));
    _history.add(WeightEntry(kg: kg, at: DateTime.utc(2026, 8, 21, 7)));
    _controller.add(List.of(_history));
  }

  Future<void> close() => _controller.close();
}

// ── Messages + handlers ──────────────────────────────────────────────────

final class WatchDailyJournalQuery() extends WatchQuery<List<Meal>>;

final class LogMealCommand({
  required final String name,
  required final int kcal,
}) extends Command<Meal> {
  @override
  Map<String, Object?> get params => {'name': name, 'kcal': kcal};
}

final class DeleteMealCommand({required final String id})
    extends Command<void> {
  @override
  Map<String, Object?> get params => {'id': id};
}

final class GetDailySummaryQuery() extends ReadQuery<DailySummary>;

final class SearchFoodQuery({required final String text})
    extends ReadQuery<List<Food>> {
  @override
  Map<String, Object?> get params => {'text': text};
}

final class UpdateWeightCommand({required final double kg})
    extends Command<void> {
  @override
  Map<String, Object?> get params => {'kg': kg};
}

final class WatchWeightHistoryQuery() extends WatchQuery<List<WeightEntry>>;

class WatchDailyJournalHandler({required final JournalRepository repository})
    implements WatchHandler<WatchDailyJournalQuery, List<Meal>> {
  @override
  Stream<List<Meal>> watch(WatchDailyJournalQuery query) =>
      repository.watchToday();
}

class LogMealHandler({required final JournalRepository repository})
    implements CommandHandler<LogMealCommand, Meal> {
  @override
  Future<Meal> run(LogMealCommand command) =>
      repository.logMeal(command.name, command.kcal);
}

class DeleteMealHandler({required final JournalRepository repository})
    implements CommandHandler<DeleteMealCommand, void> {
  @override
  Future<void> run(DeleteMealCommand command) =>
      repository.deleteMeal(command.id);
}

class GetDailySummaryHandler({required final JournalRepository repository})
    implements ReadHandler<GetDailySummaryQuery, DailySummary> {
  @override
  Future<DailySummary> read(GetDailySummaryQuery query) => repository.summary();
}

class SearchFoodHandler({required final FoodRepository repository})
    implements ReadHandler<SearchFoodQuery, List<Food>> {
  @override
  Future<List<Food>> read(SearchFoodQuery query) =>
      repository.search(query.text);
}

class UpdateWeightHandler({required final WeightRepository repository})
    implements CommandHandler<UpdateWeightCommand, void> {
  @override
  Future<void> run(UpdateWeightCommand command) =>
      repository.update(command.kg);
}

class WatchWeightHistoryHandler({required final WeightRepository repository})
    implements WatchHandler<WatchWeightHistoryQuery, List<WeightEntry>> {
  @override
  Stream<List<WeightEntry>> watch(WatchWeightHistoryQuery query) =>
      repository.watchHistory();
}

// ── ViewModels ───────────────────────────────────────────────────────────

class const JournalState({
  required final Async<List<Meal>> entries,
  required final Async<DailySummary> summary,
  final String? lastLoggedId,
}) {
  Map<String, Object?> toJson() => {
    'entries': entries,
    'summary': summary,
    'lastLoggedId': lastLoggedId,
  };

  JournalState copyWith({
    Async<List<Meal>>? entries,
    Async<DailySummary>? summary,
    String? lastLoggedId,
  }) => JournalState(
    entries: entries ?? this.entries,
    summary: summary ?? this.summary,
    lastLoggedId: lastLoggedId ?? this.lastLoggedId,
  );
}

sealed class JournalEvent {}

final class const MealLogged(final String id) implements JournalEvent {
  Map<String, Object?> toJson() => {'id': id};
}

final class const JournalFailed(final Object error) implements JournalEvent {
  Map<String, Object?> toJson() => {'error': error};
}

class JournalViewModel extends ViewModel<JournalState, JournalEvent> {
  JournalViewModel()
    : super(
        const JournalState(entries: Async.loading(), summary: Async.loading()),
      ) {
    watch(
      WatchDailyJournalQuery(),
      onState: (entries) => setState(state.copyWith(entries: entries)),
    );
  }

  Future<Async<Meal>> logMeal(String name, int kcal) => run(
    LogMealCommand(name: name, kcal: kcal),
    policy: const RunPolicy.droppable(),
    onSuccess: (meal) {
      setState(state.copyWith(lastLoggedId: meal.id));
      sendEvent(MealLogged(meal.id));
    },
    onError: (error, _) => sendEvent(JournalFailed(error)),
  );

  Future<Async<void>> deleteMeal(String id) => run(
    DeleteMealCommand(id: id),
    policy: const RunPolicy.sequential(),
    onError: (error, _) => sendEvent(JournalFailed(error)),
  );

  Future<Async<DailySummary>> refreshSummary() => read(
    GetDailySummaryQuery(),
    policy: const RunPolicy.restartable(),
    current: state.summary,
    onState: (summary) => setState(state.copyWith(summary: summary)),
  );
}

class const FoodSearchState({
  required final String text,
  required final Async<List<Food>> hits,
}) {
  Map<String, Object?> toJson() => {'text': text, 'hits': hits};
}

class FoodSearchViewModel extends ViewModel<FoodSearchState, Never> {
  FoodSearchViewModel()
    : super(const FoodSearchState(text: '', hits: Async.data([])));

  Future<Async<List<Food>>> search(String text) => read(
    SearchFoodQuery(text: text),
    policy: const RunPolicy.restartable(debounce: Duration(milliseconds: 30)),
    current: state.hits,
    onState: (hits) => setState(FoodSearchState(text: text, hits: hits)),
  );
}

class const WeightState({
  required final Async<List<WeightEntry>> history,
  required final Async<void> update,
}) {
  Map<String, Object?> toJson() => {'history': history, 'update': update};

  WeightState copyWith({
    Async<List<WeightEntry>>? history,
    Async<void>? update,
  }) => WeightState(
    history: history ?? this.history,
    update: update ?? this.update,
  );
}

class WeightViewModel extends ViewModel<WeightState, Never> {
  WeightViewModel()
    : super(
        const WeightState(history: Async.loading(), update: Async.data(null)),
      ) {
    watch(
      WatchWeightHistoryQuery(),
      onState: (history) => setState(state.copyWith(history: history)),
    );
  }

  Future<Async<void>> update(double kg) => run(
    UpdateWeightCommand(kg: kg),
    policy: const RunPolicy.sequential(),
    optimistic: const AsyncData(null),
    onState: (update) => setState(state.copyWith(update: update)),
  );
}

// ── Scenario ─────────────────────────────────────────────────────────────

Future<Trace> recordScenario() async {
  final journal = InMemoryJournalRepository();
  final weight = InMemoryWeightRepository();
  final mediator = Mediator()
    ..registerQueryHandler(WatchDailyJournalHandler(repository: journal))
    ..registerCommandHandler(LogMealHandler(repository: journal))
    ..registerCommandHandler(DeleteMealHandler(repository: journal))
    ..registerQueryHandler(GetDailySummaryHandler(repository: journal))
    ..registerQueryHandler(SearchFoodHandler(repository: FoodApiRepository()))
    ..registerCommandHandler(UpdateWeightHandler(repository: weight))
    ..registerQueryHandler(WatchWeightHistoryHandler(repository: weight));

  // The framework's console handler would print the sample error below;
  // a silent one stands in for the scenario, and the recorder chains onto
  // it as it would onto the real one.
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (_) {};
  addTearDown(() => FlutterError.onError = previousOnError);

  final sink = MemorySink();
  final recorder = TelemetryRecorder(
    sinks: [sink],
    sessionId: 'sample',
    app: 'evolveme',
    environment: 'preprod',
    device: 'Pixel 8 Pro · Android 15',
    platform: 'android',
    debug: true,
    labels: const {'build': '412', 'flavor': 'sample'},
  );
  Chassis.initialize(mediator, telemetry: recorder);
  addTearDown(Chassis.reset);

  Future<void> tick([int ms = 5]) =>
      Future<void>.delayed(Duration(milliseconds: ms));

  Telemetry.log('app.started', data: {'coldStart': true});

  final journalVm = JournalViewModel();
  final weightVm = WeightViewModel();
  await tick();

  // A command, then a second one dropped while the first is in flight.
  final first = journalVm.logMeal('Greek yogurt, 200 g', 142);
  final dropped = journalVm.logMeal('Greek yogurt, 200 g', 142);
  await Future.wait([first, dropped]);
  await tick();

  // A read that succeeds, refreshed with restartable.
  await journalVm.refreshSummary();
  await tick();

  // Debounced searches: two calls coalesce, the last one dispatches; then a
  // superseded one.
  final searchVm = FoodSearchViewModel();
  unawaited(searchVm.search('g'));
  unawaited(searchVm.search('gr'));
  final third = searchVm.search('gre');
  await third;
  final superseded = searchVm.search('grap');
  await tick(35); // the debounce window fires, dispatching `grap`
  final latest = searchVm.search('grape'); // supersedes `grap` in flight
  await Future.wait([superseded, latest]);
  await tick();

  // Sequential optimistic updates: the second queues behind the first.
  final w1 = weightVm.update(73.9);
  final w2 = weightVm.update(73.8);
  await Future.wait([w1, w2]);
  await tick();

  // A failing read (soft error carrying the previous summary).
  journal.failSummary = true;
  await journalVm.refreshSummary();
  journal.failSummary = false;
  Telemetry.log('session.expired', data: {'status': 401, 'token': 'secret'});
  await tick();

  // Two sequential deletes of the same entry: the second fails.
  final id = journalVm.state.lastLoggedId!;
  final d1 = journalVm.deleteMeal(id);
  final d2 = journalVm.deleteMeal(id);
  await Future.wait([d1, d2]);
  await tick();

  // A ViewModel disposed with its watch active.
  weightVm.dispose();
  await tick();
  searchVm.dispose();
  journalVm.dispose();
  await tick();

  // Errors outside any flow, once everything is disposed: a widget still
  // bound to the journal throws on its next build — the framework reports
  // it — and a fire-and-forget sync fails in the root isolate (invoked
  // here as the engine would; a real unhandled error would fail the test).
  FlutterError.reportError(
    FlutterErrorDetails(
      exception: FlutterError(
        'A JournalViewModel was used after being disposed.\n'
        'Once you have called dispose() on a JournalViewModel, it can no '
        'longer be used.',
      ),
      stack: StackTrace.current,
      library: 'widgets library',
      context: ErrorDescription('building JournalScreen(dirty)'),
    ),
  );
  PlatformDispatcher.instance.onError!(SyncFailure(), StackTrace.current);
  await tick();

  await recorder.close();
  await journal.close();
  await weight.close();
  return sink.trace!;
}

/// `kind[#dispatchId][ vm]` per event — the order under test.
List<String> summary(Trace trace) => [
  for (final e in trace.events)
    '${e.kind.name}'
        '${e.dispatchId == null ? '' : '#${e.dispatchId}'}'
        '${e.vm == null ? '' : ' ${e.vm}'}',
];

void main() {
  final fixture = File(
    '../chassis_trace/test/fixtures/sample.chassis-trace.json',
  );

  test('the scenario records the expected flows', () async {
    final trace = await recordScenario();
    final s = summary(trace);

    expect(trace.header.handlers, hasLength(7));
    expect(s.first, 'custom');
    expect(s, contains('viewModelCreated JournalViewModel#1'));
    expect(s, contains('viewModelCreated WeightViewModel#2'));
    expect(s, contains('viewModelCreated FoodSearchViewModel#3'));

    // Dropped: the second log shares the first's winner.
    final dropped = trace.events.firstWhere(
      (e) =>
          e.kind == TraceEventKind.policyOutcome &&
          e.data['decision'] == 'dropped',
    );
    expect(dropped.data['winnerDispatchId'], isNotNull);

    // Debounced: three requests, one dispatch; then one superseded result.
    expect(
      trace.events.where(
        (e) =>
            e.kind == TraceEventKind.policyOutcome &&
            e.data['decision'] == 'debounced',
      ),
      hasLength(5),
    );
    expect(
      trace.events.where(
        (e) =>
            e.kind == TraceEventKind.resultReceived &&
            e.data['invalidation'] == 'superseded',
      ),
      hasLength(1),
    );

    // Queued + optimistic.
    expect(
      trace.events.where(
        (e) =>
            e.kind == TraceEventKind.policyOutcome &&
            e.data['decision'] == 'queued',
      ),
      hasLength(2),
    );
    expect(
      trace.events.where(
        (e) =>
            e.kind == TraceEventKind.resultReceived &&
            e.data['wasOptimistic'] == true,
      ),
      hasLength(2),
    );

    // Two failures: the summary timeout and the double delete.
    final failures = trace.events.where(
      (e) =>
          e.kind == TraceEventKind.resultReceived &&
          ((e.data['result'] as Map)[r'$type'] as String).startsWith(
            'AsyncError',
          ),
    );
    expect(failures, hasLength(2));

    // Redaction reached the custom event.
    final expired = trace.events.firstWhere(
      (e) =>
          e.kind == TraceEventKind.custom &&
          e.data['name'] == 'session.expired',
    );
    expect((expired.data['data'] as Map)['token'], {r'$redacted': true});

    // Two errors outside any flow, last: the framework's, then the
    // isolate's — neither with a ViewModel or a dispatch.
    final uncaught = trace.events
        .where((e) => e.kind == TraceEventKind.uncaughtError)
        .toList();
    expect(s.sublist(s.length - 2), ['uncaughtError', 'uncaughtError']);
    expect(uncaught.map((e) => e.data['source']), ['framework', 'isolate']);
    final build = uncaught.first.data;
    expect(build['library'], 'widgets library');
    expect(build['context'], 'building JournalScreen(dirty)');
    expect(build['fatal'], isTrue);
    expect((build['error'] as Map)[r'$type'], 'FlutterError');
    expect(build['coalesced'], 0);
    final sync = uncaught.last.data;
    expect(sync['fatal'], isFalse);
    expect((sync['error'] as Map)[r'$type'], 'SyncFailure');
    expect(sync['stackTrace'], isA<String>());

    // Disposal closes the weight watch first.
    final weightDisposed = s.indexOf('viewModelDisposed WeightViewModel#2');
    expect(s[weightDisposed - 1], startsWith('watchEnded'));
    expect(trace.events[weightDisposed - 1].data['reason'], 'disposed');

    // Round trip through the codec.
    expect(
      TraceCodec.decode(TraceCodec.encodeJson(trace)).toJson(),
      trace.toJson(),
    );
  });

  test('the committed fixture is up to date', () async {
    final trace = await recordScenario();
    if (Platform.environment['UPDATE_FIXTURES'] == '1') {
      fixture.parent.createSync(recursive: true);
      fixture.writeAsStringSync(
        '${TraceCodec.encodeJson(trace, pretty: true)}\n',
      );
    }
    expect(
      fixture.existsSync(),
      isTrue,
      reason: 'run UPDATE_FIXTURES=1 flutter test test/fixture_test.dart',
    );
    final committed = TraceCodec.decode(fixture.readAsStringSync());
    expect(committed.header.id, 'sample');
    expect(summary(committed), summary(trace));
  }, timeout: const Timeout(Duration(seconds: 30)));
}
