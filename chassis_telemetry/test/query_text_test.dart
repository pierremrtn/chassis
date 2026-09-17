// Text renderings: short goldens on the sample trace.
import 'dart:io';

import 'package:chassis_telemetry/trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final trace = TraceCodec.decode(
    File('test/fixtures/sample.chassis-trace.json').readAsStringSync(),
  );
  final model = SessionModel.build(trace);

  group('time', () {
    test('formatClock', () {
      expect(formatClock(0), '00:00:00.000');
      expect(formatClock(4430000), '00:00:04.430');
      expect(formatClock(3661001000), '01:01:01.001');
      expect(formatClock(-5), '00:00:00.000');
      expect(formatClockShort(4430000), '00:04.430');
      expect(formatClockShort(3661001000), '01:01:01.001');
    });

    test('formatDuration', () {
      expect(formatDuration(42), '42 µs');
      expect(formatDuration(1400), '1.4 ms');
      expect(formatDuration(230000), '230 ms');
      expect(formatDuration(1400000), '1.4 s');
      expect(formatDuration(42000000), '42 s');
      expect(formatDuration(180000000), '3 min');
    });
  });

  group('renderValue', () {
    test('trees, leaves, caps', () {
      final value = {
        r'$type': 'JournalState',
        'entries': {
          r'$type': 'AsyncData<List<Meal>>',
          'value': [
            {r'$type': 'Meal', 'id': 'a', 'kcal': 1},
          ],
        },
        'when': {r'$type': 'DateTime', r'$repr': '2026-08-21T19:02:11.000Z'},
        'secret': {r'$redacted': true},
        'text': 'a\nb',
      };
      expect(renderValue(value), '''
JournalState
  entries: AsyncData<List<Meal>> · 1 item
    value: List (1)
      0: Meal
        id: 'a'
        kcal: 1
  when: 2026-08-21T19:02:11.000Z
  secret: «redacted»
  text: 'a\\nb\'''');
      expect(renderValue(value, maxDepth: 1), '''
JournalState
  entries: AsyncData<List<Meal>> · 1 item …
  when: 2026-08-21T19:02:11.000Z
  secret: «redacted»
  text: 'a\\nb\'''');
      expect(renderValue([1, 2, 3], maxItems: 2), '''
List (3)
  0: 1
  1: 2
  … 1 more''');
      expect(renderValue(null), 'null');
      expect(renderValue({r'$type': 'Empty'}), 'Empty');
      expect(
        renderValue({
          r'$type': 'Map',
          r'$entries': [
            [1, 'a'],
          ],
        }),
        '''
Map (1)
  0: List (2)
    0: 1
    1: 'a\'''',
      );
    });
  });

  group('renderEventLine', () {
    test('seq, clock, kind, subject · detail, owner, flow', () {
      expect(
        renderEventLine(model, model.eventAt(12)!),
        '#12     +00:00.007   dispatchRequested  '
        'LogMealCommand · droppable                        '
        'JournalViewModel#1  flow #3',
      );
      expect(
        renderEventLine(model, model.eventAt(16)!),
        '#16     +00:00.007   policyOutcome      '
        'LogMealCommand · dropped · winner #3              '
        'JournalViewModel#1  flow #4',
      );
      expect(
        renderEventLine(model, model.eventAt(1)!),
        '#1      +00:00.000   custom             app.started · coldStart',
      );
      expect(
        renderEventLine(model, model.eventAt(70)!),
        '#70     +00:00.345   resultReceived     '
        'GetDailySummaryQuery · AsyncError · TimeoutFail…  '
        'JournalViewModel#1  flow #13',
      );
      expect(
        renderEventLine(model, model.eventAt(88)!),
        '#88     +00:00.416   viewModelDisposed  '
        'JournalViewModel · disposed                       '
        'JournalViewModel#1',
      );
    });

    test('renderEvents adds the cursor trailer when capped', () {
      final text = renderEvents(model, eventsWhere(model, limit: 2));
      expect(text.split('\n'), hasLength(3));
      expect(text.split('\n').last, '… more events after seq 2');
      expect(
        renderEvents(
          model,
          eventsWhere(model, limit: 2),
          moreHint: 'continue with --after-seq {seq}',
        ).split('\n').last,
        'continue with --after-seq 2',
      );
      expect(
        renderEvents(model, eventsWhere(model, afterSeq: 90)),
        '(no events)',
      );
    });
  });

  group('renderOverview', () {
    test('header lines and tables', () {
      final lines = renderOverview(overviewOf(model)).split('\n');
      expect(
        lines[0],
        'session sample · evolveme · preprod · Pixel 8 Pro · Android 15 '
        '(android, debug)',
      );
      expect(
        lines[1],
        'started 2026-08-23T10:29:23.006844Z · duration 418 ms · '
        '90 events · last seq 90',
      );
      expect(
        lines[2],
        'recorder chassis_telemetry 0.1.0 · labels build=412 flavor=sample',
      );
      expect(lines[4], 'ViewModels (3, 0 alive)');
      expect(
        lines[5],
        '  JournalViewModel#1        disposed · created +00:00.000 · '
        'disposed +00:00.416 · 10 states · 6 dispatches · 1 watch · '
        '2 errors · 1 dropped',
      );
      expect(lines[9], 'Messages (7)');
      expect(
        lines[12],
        '  LogMealCommand            command · → LogMealHandler · '
        '2 dispatches · 1 dropped · median 44 ms',
      );
      expect(
        lines[15],
        '  WatchDailyJournalQuery    watch · → WatchDailyJournalHandler · '
        '1 watch · median lifetime 417 ms',
      );
      expect(
        lines[18],
        'Policy outcomes: immediate 5 · dropped 1 · debounced 5 · queued 2',
      );
      expect(lines[19], 'Errors: 4 (2 uncaught) · Custom events: 2');
    });
  });

  group('renderChain', () {
    test('a command with params, steps, result, effects', () {
      expect(
        renderChain(model, chainOf(model, 3)!),
        '''
flow #3 · command · LogMealCommand · JournalViewModel#1 · → LogMealHandler · done · policy droppable
params
  name: 'Greek yogurt, 200 g'
  kcal: 142
chain
  #12   +00:00.007            dispatchRequested #3 · JournalViewModel · LogMealCommand
  #13   +00:00.007 +9 µs      policyOutcome immediate · no flow in progress
  #14   +00:00.007 +14 µs     dispatchSent → LogMealHandler · LogMealCommand
  #17   +00:00.051 +44 ms     resultReceived AsyncData<Meal> · invalidation none
  total 44 ms · handler 44 ms · wait 23 µs
result
  AsyncData<Meal>
    value: Meal
      id: '8f21-b0'
      name: 'Greek yogurt, 200 g'
      kcal: 142
      macros: Macros
        protein: 18.4
        carbs: 9.1
      loggedAt: 2026-08-21T19:02:11.000Z
effects
  #18     +00:00.051   stateChanged       JournalState · 1 field changed                    JournalViewModel#1
  #19     +00:00.051   eventSent          MealLogged · buffered                             JournalViewModel#1''',
      );
    });

    test('a dropped request', () {
      expect(renderChain(model, chainOf(model, 4)!), '''
flow #4 · command · LogMealCommand · JournalViewModel#1 · → LogMealHandler · dropped · policy droppable
params
  name: 'Greek yogurt, 200 g'
  kcal: 142
chain
  #15   +00:00.007            dispatchRequested #4 · JournalViewModel · LogMealCommand
  #16   +00:00.007 +104 µs    policyOutcome dropped · run #3 in flight — takes its result
  total 104 µs''');
    });

    test('a watch shows its last emission', () {
      final text = renderChain(model, chainOf(model, 2)!);
      expect(
        text.split('\n').first,
        'flow #2 · watch · WatchWeightHistoryQuery · WeightViewModel#2 · '
        '→ WatchWeightHistoryHandler · ended',
      );
      expect(text, contains('last emission (#64, 3 total)'));
      expect(
        text,
        contains('  #84   +00:00.408 +103 ms    watchEnded disposed'),
      );
      expect(text, isNot(contains('handler ')));
    });
  });

  group('renderState', () {
    test('snapshot, tree, diff', () {
      final state = stateOf(
        model,
        VmSelector.parse('JournalViewModel'),
        atSeq: 18,
        withDiff: true,
      )!;
      expect(renderState(state), '''
JournalViewModel#1 · disposed
state #18 +00:00.051 · JournalState · previous #9
JournalState
  entries: AsyncData<List<Meal>> · 0 items
    value: List (0)
  summary: AsyncLoading<DailySummary>
    previous: null
  lastLoggedId: '8f21-b0'
diff vs #9
~ lastLoggedId: null → '8f21-b0\'''');
    });

    test('an initial state, and an unchanged diff', () {
      final initial = stateOf(
        model,
        VmSelector.parse('FoodSearchViewModel'),
        atSeq: 28,
        withDiff: true,
      )!;
      expect(
        renderState(initial).split('\n')[1],
        'state #28 +00:00.100 · FoodSearchState (initial)',
      );
      final same = stateOf(
        model,
        VmSelector.parse('JournalViewModel'),
        atSeq: 4,
        withDiff: true,
      )!;
      expect(renderState(same), endsWith('diff vs #2\n(no change)'));
    });

    test('renderDiff lists additions and removals', () {
      final diff = diffValues(
        {
          'a': 1,
          'gone': [1],
        },
        {'a': 1, 'fresh': 'x'},
      );
      expect(
        renderDiff(
          diff,
          {
            'a': 1,
            'gone': [1],
          },
          {'a': 1, 'fresh': 'x'},
        ),
        "+ fresh: 'x'\n- gone: List (1)",
      );
    });
  });

  group('renderErrors', () {
    test('event line, description, short chain, stack head', () {
      final lines = renderErrors(model, errorsOf(model)).split('\n');
      expect(
        lines[0],
        '#70     +00:00.345   resultReceived     '
        'GetDailySummaryQuery · AsyncError · TimeoutFail…  '
        'JournalViewModel#1  flow #13',
      );
      expect(
        lines[1],
        '  TimeoutFailure · TimeoutException: summary service did not answer',
      );
      expect(
        lines[2],
        '  dispatchRequested → immediate → dispatchSent → '
        'AsyncError<DailySummary> · total 33 ms',
      );
      expect(
        lines[3],
        startsWith('  #0      InMemoryJournalRepository.summary'),
      );
      expect(renderErrors(model, const []), '(no errors)');
    });

    test('an uncaught error: event line, description, source, stack', () {
      final lines = renderErrors(model, errorsOf(model)).split('\n');
      final build = lines.indexWhere((l) => l.startsWith('#89 '));
      expect(
        lines[build],
        '#89     +00:00.417   uncaughtError      '
        'FlutterError · A JournalViewModel was used afte…',
      );
      expect(
        lines[build + 1],
        '  FlutterError · A JournalViewModel was used after being disposed.',
      );
      expect(
        lines[build + 2],
        '  framework · fatal · widgets library · building JournalScreen(dirty)',
      );
      expect(lines[build + 3], startsWith('  #0      recordScenario'));
      final sync = lines.indexWhere((l) => l.startsWith('#90 '));
      expect(
        lines[sync],
        '#90     +00:00.417   uncaughtError      '
        'SyncFailure · SyncException: journal sync faile…',
      );
      expect(lines[sync + 2], '  isolate · non-fatal');
    });
  });
}
