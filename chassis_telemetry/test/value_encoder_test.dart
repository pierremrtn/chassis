import 'package:chassis/chassis.dart';
import 'package:chassis_telemetry/chassis_telemetry.dart';
import 'package:flutter_test/flutter_test.dart';

enum Color { red, green }

class const Macros({
  required final double protein,
  required final double carbs,
}) {
  Map<String, Object?> toJson() => {'protein': protein, 'carbs': carbs};
}

class const Meal({
  required final String id,
  required final int kcal,
  required final Macros macros,
}) {
  Map<String, Object?> toJson() => {'id': id, 'kcal': kcal, 'macros': macros};
}

class Opaque {
  @override
  String toString() => 'Opaque(42)';
}

class ToJsonReturnsList {
  List<int> toJson() => [1, 2, 3];
}

class ThrowingToJson {
  Object toJson() => throw StateError('nope');

  @override
  String toString() => 'ThrowingToJson()';
}

class ThrowingToString {
  @override
  String toString() => throw StateError('boom');
}

final class LogMealCommand({
  required final String name,
  required final int kcal,
}) extends Command<void> {
  @override
  Map<String, Object?> get params => {'name': name, 'kcal': kcal};
}

final class LoginCommand({required final String password})
    extends Command<void> {
  @override
  Map<String, Object?> get params => {'password': password};
}

final class WatchJournalQuery() extends WatchQuery<int>;

class Node {
  Node? child;
}

void main() {
  const encoder = ValueEncoder();

  group('primitives', () {
    test('pass through', () {
      expect(encoder.encode(null), isNull);
      expect(encoder.encode(true), isTrue);
      expect(encoder.encode(42), 42);
      expect(encoder.encode(1.5), 1.5);
      expect(encoder.encode('hi'), 'hi');
    });

    test('non-finite doubles are described, not emitted as JSON', () {
      expect(encoder.encode(double.nan), {r'$type': 'double', r'$repr': 'NaN'});
      expect(encoder.encode(double.infinity), {
        r'$type': 'double',
        r'$repr': 'Infinity',
      });
    });

    test('strings are truncated with an ellipsis', () {
      const small = ValueEncoder(maxStringLength: 5);
      expect(small.encode('abcdefgh'), 'abcde…');
      expect(small.encode('abcde'), 'abcde');
    });

    test('enum, DateTime, Duration, Uri', () {
      expect(encoder.encode(Color.red), {r'$type': 'Color', r'$repr': 'red'});
      expect(encoder.encode(DateTime.utc(2026, 8, 21, 19, 2, 11)), {
        r'$type': 'DateTime',
        r'$repr': '2026-08-21T19:02:11.000Z',
      });
      expect(encoder.encode(const Duration(milliseconds: 230)), {
        r'$type': 'Duration',
        r'$repr': '0:00:00.230000',
      });
      expect(encoder.encode(Uri.parse('https://x.y/z')), {
        r'$type': 'Uri',
        r'$repr': 'https://x.y/z',
      });
    });
  });

  group('Async', () {
    test('data / loading / error shapes, with the runtime type name', () {
      expect(encoder.encode(const AsyncData<int>(1)), {
        r'$type': 'AsyncData<int>',
        'value': 1,
      });
      expect(encoder.encode(const Async<int>.loading()), {
        r'$type': 'AsyncLoading<int>',
        'previous': null,
      });
      expect(encoder.encode(const Async<int>.loading(previous: AsyncData(3))), {
        r'$type': 'AsyncLoading<int>',
        'previous': {r'$type': 'AsyncData<int>', 'value': 3},
      });
      final error = encoder.encode(
        Async<int>.error(
          StateError('bad'),
          stackTrace: StackTrace.fromString('#0 main'),
          previous: const AsyncData(2),
        ),
      );
      expect(error, {
        r'$type': 'AsyncError<int>',
        'error': {r'$type': 'StateError', r'$repr': 'Bad state: bad'},
        'stackTrace': '#0 main',
        'previous': {r'$type': 'AsyncData<int>', 'value': 2},
      });
    });
  });

  group('messages', () {
    test('commands and queries spread their params under \$type', () {
      expect(encoder.encode(LogMealCommand(name: 'yogurt', kcal: 142)), {
        r'$type': 'LogMealCommand',
        'name': 'yogurt',
        'kcal': 142,
      });
      expect(encoder.encode(WatchJournalQuery()), {
        r'$type': 'WatchJournalQuery',
      });
    });

    test('params named like secrets are redacted', () {
      expect(encoder.encode(LoginCommand(password: 'hunter2')), {
        r'$type': 'LoginCommand',
        'password': {r'$redacted': true},
      });
      expect(encoder.encodeFields({'accessToken': 'x', 'user': 'pierre'}), {
        'accessToken': {r'$redacted': true},
        'user': 'pierre',
      });
    });

    test('the redacted key set is configurable', () {
      const none = ValueEncoder(redactedKeys: {});
      expect(none.encodeFields({'password': 'visible'}), {
        'password': 'visible',
      });
      const custom = ValueEncoder(redactedKeys: {'ssn'});
      expect(custom.encodeFields({'SSN': '1', 'password': 'p'}), {
        'SSN': {r'$redacted': true},
        'password': 'p',
      });
    });
  });

  group('collections', () {
    test('iterables become arrays, recursively', () {
      expect(encoder.encode([1, 'a', Color.green]), [
        1,
        'a',
        {r'$type': 'Color', r'$repr': 'green'},
      ]);
      expect(encoder.encode({1, 2}), [1, 2]);
    });

    test('long iterables are capped with a trailing marker', () {
      const small = ValueEncoder(maxItems: 2);
      expect(small.encode([1, 2, 3, 4, 5]), [
        1,
        2,
        {r'$truncated': 'items', 'omitted': 3},
      ]);
      expect(small.encode({1, 2, 3, 4, 5}), [
        1,
        2,
        {r'$truncated': 'items', 'omitted': 3},
      ]);
    });

    test('lazy iterables stop at the cap without traversing their length', () {
      var visited = 0;
      Iterable<int> values() sync* {
        for (var i = 0; i < 10000; i++) {
          visited++;
          yield i;
        }
      }

      expect(const ValueEncoder(maxItems: 2).encode(values()), [
        0,
        1,
        {r'$truncated': 'items'},
      ]);
      expect(
        visited,
        3,
        reason: 'only one lookahead is needed to detect truncation',
      );
    });

    test('a zero cap only probes the first item of a lazy iterable', () {
      Iterable<int> values() sync* {
        yield 1;
        throw StateError('the rest must not be traversed');
      }

      expect(const ValueEncoder(maxItems: 0).encode(values()), [
        {r'$truncated': 'items'},
      ]);
    });

    test('string-keyed maps spread their entries under \$type Map', () {
      expect(encoder.encode({'a': 1, 'b': null}), {
        r'$type': 'Map',
        'a': 1,
        'b': null,
      });
    });

    test('maps with non-string keys use \$entries', () {
      expect(encoder.encode({1: 'one', Color.red: 'r'}), {
        r'$type': 'Map',
        r'$entries': [
          [1, 'one'],
          [
            {r'$type': 'Color', r'$repr': 'red'},
            'r',
          ],
        ],
      });
    });

    test('map entries are capped too', () {
      const small = ValueEncoder(maxItems: 1);
      expect(small.encode({'a': 1, 'b': 2}), {
        r'$type': 'Map',
        'a': 1,
        r'$truncated': 'items',
        'omitted': 1,
      });
      expect(small.encode({1: 'a', 2: 'b'}), {
        r'$type': 'Map',
        r'$entries': [
          [1, 'a'],
        ],
        r'$truncated': 'items',
        'omitted': 1,
      });
    });
  });

  group('objects', () {
    test('toJson() maps are spread under the runtime type, recursively', () {
      expect(
        encoder.encode(
          const Meal(
            id: '8f21',
            kcal: 142,
            macros: Macros(protein: 18.4, carbs: 9.1),
          ),
        ),
        {
          r'$type': 'Meal',
          'id': '8f21',
          'kcal': 142,
          'macros': {r'$type': 'Macros', 'protein': 18.4, 'carbs': 9.1},
        },
      );
    });

    test('toJson() returning a non-map is wrapped in \$value', () {
      expect(encoder.encode(ToJsonReturnsList()), {
        r'$type': 'ToJsonReturnsList',
        r'$value': [1, 2, 3],
      });
    });

    test('objects without toJson fall back to toString', () {
      expect(encoder.encode(Opaque()), {
        r'$type': 'Opaque',
        r'$repr': 'Opaque(42)',
      });
    });

    test('a throwing toJson falls back to toString', () {
      expect(encoder.encode(ThrowingToJson()), {
        r'$type': 'ThrowingToJson',
        r'$repr': 'ThrowingToJson()',
      });
    });

    test('a throwing toString is described, never rethrown', () {
      final encoded = encoder.encode(ThrowingToString()) as Map;
      expect(encoded[r'$type'], 'ThrowingToString');
      expect(encoded[r'$repr'], contains('toString() threw'));
    });

    test('records and private implementation types read cleanly', () {
      expect(encoder.encode((1, name: 'x')), {
        r'$type': '(int, {String name})',
        r'$repr': '(1, name: x)',
      });
      expect(encoder.encode(<String, int>{}), {r'$type': 'Map'});
    });
  });

  group('bounds', () {
    test('depth is capped with a marker', () {
      const shallow = ValueEncoder(maxDepth: 2);
      final encoded = shallow.encode([
        [
          [1],
        ],
      ]);
      final leaf = ((encoded as List).single as List).single as Map;
      expect(leaf[r'$truncated'], 'depth');
      expect(leaf[r'$type'], contains('List<int>'));
    });

    test('a cyclic object graph terminates', () {
      final a = Node();
      a.child = a;
      // No toJson: falls back to toString at depth 0 — no recursion at all.
      expect(encoder.encode(a), {
        r'$type': 'Node',
        r'$repr': "Instance of 'Node'",
      });
      // A cyclic list hits the depth cap.
      final list = <Object?>[];
      list.add(list);
      final encoded = encoder.encode(list) as List;
      var depth = 0;
      Object? cursor = encoded;
      while (cursor is List) {
        depth++;
        cursor = cursor.single;
      }
      expect(depth, 8);
      expect(cursor, isA<Map<Object?, Object?>>());
    });

    test('stack traces are bounded', () {
      const small = ValueEncoder(maxStackTraceLength: 3);
      expect(small.encodeStackTrace(StackTrace.fromString('abcdef')), 'abc…');
      expect(small.encodeStackTrace(null), isNull);
    });
  });
}
