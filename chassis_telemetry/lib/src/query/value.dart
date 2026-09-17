/// Helpers over the encoded `Value` shape of the trace format
/// (`TRACE_FORMAT.md` § Values): `null`, booleans, numbers, strings, JSON
/// arrays, and `{"$type": ..., ...fields}` objects — including the `Async`
/// shapes, `$repr` leaves, `$redacted` and `$truncated` markers.
///
/// These are the Dart counterparts of the viewer's `trace/value.ts`: the
/// viewer and the query layer describe values with the same words.
library;

/// Views an object-shaped value (a decoded JSON map) as a string-keyed map,
/// or null for anything else.
Map<String, Object?>? asObject(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is Map) return value.cast<String, Object?>();
  return null;
}

/// Whether [value] is an object (a map), as opposed to a scalar or a list.
bool isValueObject(Object? value) => value is Map;

/// The fields of an object: every entry whose key is not a `$` marker (or
/// the `omitted` count that accompanies `$truncated`).
List<MapEntry<String, Object?>> fieldsOf(Map<String, Object?> object) => [
  for (final entry in object.entries)
    if (!entry.key.startsWith(r'$') && entry.key != 'omitted') entry,
];

/// The three shapes of an encoded `Async<T>`.
enum AsyncKind { data, loading, error }

/// The async shape of [value], or null when it is not an `Async` value.
AsyncKind? asyncKindOf(Object? value) {
  final type = asObject(value)?[r'$type'];
  if (type is! String) return null;
  if (type.startsWith('AsyncData<')) return AsyncKind.data;
  if (type.startsWith('AsyncLoading<')) return AsyncKind.loading;
  if (type.startsWith('AsyncError<')) return AsyncKind.error;
  return null;
}

/// Whether [value] is an encoded `AsyncError`.
bool isAsyncError(Object? value) => asyncKindOf(value) == AsyncKind.error;

/// The error carried by an encoded `AsyncError`, or null.
Object? errorOf(Object? value) =>
    asyncKindOf(value) == AsyncKind.error ? asObject(value)!['error'] : null;

/// The display type of a value: `int`, `double`, `String`, `bool`, `null`,
/// `List`, `redacted`, or the object's `$type`.
String typeOf(Object? value) {
  switch (value) {
    case null:
      return 'null';
    case bool():
      return 'bool';
    case int():
      return 'int';
    case num():
      return 'double';
    case String():
      return 'String';
    case List():
      return 'List';
  }
  final object = asObject(value);
  if (object == null) return 'Object';
  if (object[r'$redacted'] == true) return 'redacted';
  final type = object[r'$type'];
  return type is String ? type : 'Object';
}

/// Strips generic arguments: `AsyncData<Meal>` → `AsyncData`.
String baseType(String type) {
  final i = type.indexOf('<');
  return i == -1 ? type : type.substring(0, i);
}

/// The `T` of `AsyncData<T>` (the whole name when there is no generic).
String genericArg(String type) {
  final i = type.indexOf('<');
  return i == -1 ? type : type.substring(i + 1, type.lastIndexOf('>'));
}

/// The number of items a list-like value holds (a capped list counts its
/// omitted items), or null when it is not one.
int? countOf(Object? value) {
  if (value is List) {
    if (value.isEmpty) return 0;
    final last = asObject(value.last);
    if (last != null && last[r'$truncated'] == 'items') {
      final omitted = last['omitted'];
      return value.length - 1 + (omitted is int ? omitted : 0);
    }
    return value.length;
  }
  final object = asObject(value);
  if (object != null && object[r'$type'] == 'Map') {
    final entries = object[r'$entries'];
    if (entries is List) return entries.length;
    return fieldsOf(object).length;
  }
  return null;
}

/// Default width of [summarize].
const int maxInlineSummary = 48;

/// A short, single-line rendering of a value: `'text'`, `List (3)`,
/// `AsyncData<List<Meal>> · 2 items`, `Meal · 5 fields`, `«redacted»`.
String summarize(Object? value, {int max = maxInlineSummary}) {
  switch (value) {
    case null:
      return 'null';
    case bool() || num():
      return value.toString();
    case String():
      final quoted = "'${value.replaceAll('\n', r'\n')}'";
      return quoted.length > max ? "${quoted.substring(0, max - 1)}…'" : quoted;
    case List():
      return 'List (${countOf(value) ?? value.length})';
  }
  final object = asObject(value);
  if (object == null) return value.toString();
  if (object[r'$redacted'] == true) return '«redacted»';
  final type = typeOf(object);
  if (object[r'$truncated'] == 'depth') return '$type …';
  switch (asyncKindOf(object)) {
    case AsyncKind.data:
      final n = countOf(object['value']);
      return n == null ? type : '$type · $n ${n == 1 ? 'item' : 'items'}';
    case AsyncKind.error:
      return '$type · ${typeOf(object['error'])}';
    case AsyncKind.loading:
      return type;
    case null:
      break;
  }
  final repr = object[r'$repr'];
  if (repr is String) {
    if (type == 'DateTime' || type == 'Duration' || type == 'Uri') return repr;
    final text = '$type($repr)';
    return text.length > max ? '${text.substring(0, max - 1)}…' : text;
  }
  if (object.containsKey(r'$value')) {
    return '$type · ${summarize(object[r'$value'], max: max)}';
  }
  final n = fieldsOf(object).length;
  return n == 0 ? type : '$type · $n ${n == 1 ? 'field' : 'fields'}';
}

/// The message of an error value: the first line of its `toString()`
/// (`$repr`) — a `FlutterError` carries its whole diagnostic there — or
/// `''` when it has none.
String errorMessage(Object? error) {
  final repr = asObject(error)?[r'$repr'];
  if (repr is! String) return '';
  final newline = repr.indexOf('\n');
  return (newline == -1 ? repr : repr.substring(0, newline)).trim();
}

/// A one-line description of an error value:
/// `StateError · Bad state: journal entry 8f21-b0 was already removed`.
String describeError(Object? error) {
  final object = asObject(error);
  if (object != null) {
    final message = errorMessage(object);
    return message.isEmpty ? typeOf(object) : '${typeOf(object)} · $message';
  }
  return summarize(error);
}
