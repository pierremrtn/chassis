import 'package:chassis_telemetry/src/query/value.dart';

/// How a path differs between two values.
enum DiffKind { changed, added, removed }

/// A structural diff between two encoded values (a state before and after
/// a `stateChanged`). Paths are dotted: `entries.0.kcal`, `summary.value`.
///
/// Port of the viewer's `model/diff.ts`: the same paths, the same kinds.
class const ValueDiff({
  /// Path → kind, for every leaf or subtree that differs.
  required final Map<String, DiffKind> changes,

  /// Paths whose subtree contains a change (the ancestors of changes; the
  /// empty path stands for the root).
  required final Set<String> touched,
}) {
  /// Whether nothing differs.
  bool get isEmpty => changes.isEmpty;

  Map<String, Object?> toJson() => {
    'changes': {for (final e in changes.entries) e.key: e.value.name},
  };
}

/// Sentinel for "no value at this path" (as opposed to `null`).
const Object _absent = Object();

List<MapEntry<String, Object?>>? _childrenOf(Object? value) {
  if (value is List) {
    return [for (var i = 0; i < value.length; i++) MapEntry('$i', value[i])];
  }
  final object = asObject(value);
  if (object == null) return null;
  // Opaque leaves: toString fallbacks, redacted or truncated markers.
  if (object.containsKey(r'$repr') ||
      object.containsKey(r'$redacted') ||
      object.containsKey(r'$truncated')) {
    return null;
  }
  if (object.containsKey(r'$value')) {
    return [MapEntry(r'$value', object[r'$value'])];
  }
  final entries = object[r'$entries'];
  if (entries is List) {
    return [
      for (var i = 0; i < entries.length; i++) MapEntry('$i', entries[i]),
    ];
  }
  return fieldsOf(object);
}

String _containerType(Object? value) {
  final object = asObject(value);
  if (object == null) return 'List';
  final type = object[r'$type'];
  return type is String ? type : 'Object';
}

bool _leafEqual(Object? a, Object? b) {
  if (a == b) return true;
  final oa = asObject(a);
  final ob = asObject(b);
  if (oa != null && ob != null) {
    return oa[r'$type'] == ob[r'$type'] &&
        oa[r'$repr'] == ob[r'$repr'] &&
        oa[r'$value'] == ob[r'$value'] &&
        oa[r'$redacted'] == ob[r'$redacted'];
  }
  return false;
}

/// Diffs [before] against [after].
ValueDiff diffValues(Object? before, Object? after) {
  final changes = <String, DiffKind>{};
  final touched = <String>{};

  void mark(String path, DiffKind kind) {
    changes[path] = kind;
    final parts = path.split('.');
    for (var i = 1; i < parts.length; i++) {
      touched.add(parts.sublist(0, i).join('.'));
    }
    touched.add('');
  }

  void walk(String path, Object? a, Object? b) {
    if (identical(a, _absent) && !identical(b, _absent)) {
      return mark(path, DiffKind.added);
    }
    if (!identical(a, _absent) && identical(b, _absent)) {
      return mark(path, DiffKind.removed);
    }
    if (identical(a, _absent) || identical(b, _absent)) return;
    final ca = _childrenOf(a);
    final cb = _childrenOf(b);
    if (ca != null && cb != null) {
      if (_containerType(a) != _containerType(b)) {
        return mark(path, DiffKind.changed);
      }
      final ma = {for (final e in ca) e.key: e.value};
      final mb = {for (final e in cb) e.key: e.value};
      for (final entry in ma.entries) {
        final child = path.isEmpty ? entry.key : '$path.${entry.key}';
        if (!mb.containsKey(entry.key)) {
          mark(child, DiffKind.removed);
        } else {
          walk(child, entry.value, mb[entry.key]);
        }
      }
      for (final key in mb.keys) {
        if (!ma.containsKey(key)) {
          mark(path.isEmpty ? key : '$path.$key', DiffKind.added);
        }
      }
      return;
    }
    if (ca != null || cb != null) return mark(path, DiffKind.changed);
    if (!_leafEqual(a, b)) mark(path, DiffKind.changed);
  }

  walk('', before, after);
  return ValueDiff(changes: changes, touched: touched);
}

/// The top-level fields that changed (for "JournalState · 3 fields").
List<String> changedFields(ValueDiff diff) {
  final fields = <String>{};
  for (final path in diff.changes.keys) {
    final head = path.split('.').first;
    if (head.isNotEmpty) fields.add(head);
  }
  return fields.toList();
}

/// The value at a dotted [path] inside [value], following the same
/// children as [diffValues] (`$value`, `$entries`, list indices, fields).
/// Returns [absent] when the path does not exist.
Object? valueAt(Object? value, String path, {Object? absent}) {
  if (path.isEmpty) return value;
  var current = value;
  for (final segment in path.split('.')) {
    final children = _childrenOf(current);
    if (children == null) return absent;
    final match = children.where((e) => e.key == segment);
    if (match.isEmpty) return absent;
    current = match.first.value;
  }
  return current;
}
