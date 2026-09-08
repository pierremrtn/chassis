// Port of the viewer's diff tests (`model/session.test.ts` › diff) plus
// `valueAt`.
import 'package:chassis_telemetry/trace.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('finds changed, added, and removed paths', () {
    final before = {
      r'$type': 'S',
      'a': 1,
      'b': {
        r'$type': 'T',
        'c': 'x',
        'd': [1, 2],
      },
      'gone': true,
    };
    final after = {
      r'$type': 'S',
      'a': 2,
      'b': {
        r'$type': 'T',
        'c': 'x',
        'd': [1, 3, 4],
      },
      'fresh': null,
    };
    final diff = diffValues(before, after);
    expect(diff.changes, {
      'a': DiffKind.changed,
      'b.d.1': DiffKind.changed,
      'b.d.2': DiffKind.added,
      'fresh': DiffKind.added,
      'gone': DiffKind.removed,
    });
    expect(diff.touched, containsAll(['', 'b', 'b.d']));
    expect(changedFields(diff)..sort(), ['a', 'b', 'fresh', 'gone']);
    expect(diff.toJson(), {
      'changes': {
        'a': 'changed',
        'b.d.1': 'changed',
        'b.d.2': 'added',
        'fresh': 'added',
        'gone': 'removed',
      },
    });
  });

  test('treats leaves by type and repr', () {
    expect(
      diffValues(
        {r'$type': 'Color', r'$repr': 'red'},
        {r'$type': 'Color', r'$repr': 'red'},
      ).isEmpty,
      isTrue,
    );
    expect(
      diffValues(
        {r'$type': 'Color', r'$repr': 'red'},
        {r'$type': 'Color', r'$repr': 'blue'},
      ).changes,
      {'': DiffKind.changed},
    );
    expect(diffValues(1, '1').changes[''], DiffKind.changed);
    expect(diffValues(null, null).isEmpty, isTrue);
    expect(diffValues(null, 1).changes[''], DiffKind.changed);
  });

  test('a container replaced by a leaf, or by another type, is changed', () {
    expect(
      diffValues({r'$type': 'A', 'x': 1}, {r'$type': 'B', 'x': 1}).changes,
      {'': DiffKind.changed},
    );
    expect(diffValues([1], {r'$type': 'A'}).changes, {'': DiffKind.changed});
    expect(
      diffValues(
        {r'$type': 'A', 'x': 1},
        {
          r'$type': 'A',
          'x': [1],
        },
      ).changes,
      {'x': DiffKind.changed},
    );
  });

  test(r'walks Async shapes, $value wrappers, and $entries maps', () {
    final before = {
      r'$type': 'S',
      'items': {r'$type': 'AsyncLoading<List<int>>', 'previous': null},
      'wrapped': {r'$type': 'W', r'$value': 1},
      'map': {
        r'$type': 'Map',
        r'$entries': [
          [1, 'a'],
        ],
      },
    };
    final after = {
      r'$type': 'S',
      'items': {
        r'$type': 'AsyncData<List<int>>',
        'value': [1],
      },
      'wrapped': {r'$type': 'W', r'$value': 2},
      'map': {
        r'$type': 'Map',
        r'$entries': [
          [1, 'b'],
        ],
      },
    };
    final diff = diffValues(before, after);
    expect(diff.changes, {
      'items': DiffKind.changed,
      r'wrapped.$value': DiffKind.changed,
      'map.0.1': DiffKind.changed,
    });
  });

  test('redacted and truncated markers are opaque leaves', () {
    expect(
      diffValues({r'$redacted': true}, {r'$redacted': true}).isEmpty,
      isTrue,
    );
    expect(
      diffValues(
        {r'$type': 'X', r'$truncated': 'depth'},
        {r'$type': 'X', r'$truncated': 'depth'},
      ).isEmpty,
      isTrue,
    );
  });

  test('valueAt follows the same paths', () {
    final value = {
      r'$type': 'S',
      'b': {
        r'$type': 'T',
        'd': [1, 2],
      },
      'w': {r'$type': 'W', r'$value': 'inner'},
    };
    expect(valueAt(value, ''), value);
    expect(valueAt(value, 'b.d.1'), 2);
    expect(valueAt(value, r'w.$value'), 'inner');
    expect(valueAt(value, 'b.missing', absent: 'none'), 'none');
    expect(valueAt(value, 'b.d.1.x', absent: 'none'), 'none');
  });
}
