/// Internal helpers backing the structural equality of messages
/// (see `Command.==` / `Query.==`). Not exported.
library;

/// Map equality for message params: same keys, values compared with `==` —
/// except lists, sets and maps, which Dart compares by identity and which
/// are compared element by element here, recursively. Without that, two
/// messages built from equal collections would never be equal.
bool paramsEquals(Map<String, Object?> a, Map<String, Object?> b) =>
    _valueEquals(a, b);

/// Hash consistent with [paramsEquals]: insensitive to map insertion order,
/// and derived from the elements of lists, sets and maps rather than from
/// their identity.
int paramsHash(Map<String, Object?> params) => _valueHash(params);

bool _valueEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_valueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Set && b is Set) {
    if (a.length != b.length) return false;
    for (final element in a) {
      // The set's own lookup settles elements with value equality; an
      // element that is itself a collection needs the deep comparison.
      if (b.contains(element)) continue;
      if (!b.any((other) => _valueEquals(element, other))) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_valueEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

int _valueHash(Object? value) => switch (value) {
  List() => Object.hashAll(value.map(_valueHash)),
  Set() => Object.hashAllUnordered(value.map(_valueHash)),
  Map() => Object.hashAllUnordered(
    value.entries.map((e) => Object.hash(e.key, _valueHash(e.value))),
  ),
  _ => value.hashCode,
};
