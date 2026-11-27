import 'package:chassis/chassis.dart';

/// Keys whose values are redacted by default (matched case-insensitively,
/// on the key's own name — `password`, `accessToken`, `api_key`...). The
/// framework's rule "never put secrets in params" becomes tooling.
const Set<String> defaultRedactedKeys = {
  'password',
  'passwd',
  'secret',
  'token',
  'accesstoken',
  'refreshtoken',
  'idtoken',
  'authorization',
  'apikey',
  'api_key',
  'access_token',
  'refresh_token',
  'id_token',
};

/// Best-effort, reflection-free conversion of arbitrary Dart values into the
/// JSON `Value` shape of the trace format (`TRACE_FORMAT.md` § Values).
///
/// The encoder never throws: a value it cannot describe becomes
/// `{"$type": ..., "$repr": toString()}`. It is bounded — depth, collection
/// length, string length — so a pathological state cannot flood the trace,
/// and it redacts the values of keys named like secrets before they reach
/// any sink.
///
/// Rules, in order:
/// - `null`, `bool`, finite `num`, `String` (truncated) pass through;
/// - `Enum` → `{"$type": "Color", "$repr": "red"}`; `DateTime` (ISO 8601),
///   `Duration`, `Uri` → `{"$type", "$repr"}`;
/// - [Async] → `{"$type": "AsyncData<Meal>", "value": ...}` /
///   `{"$type": "AsyncLoading<…>", "previous": ...}` /
///   `{"$type": "AsyncError<…>", "error": ..., "stackTrace": "...",
///   "previous": ...}`;
/// - [Command] / [Query] → `{"$type": "LogMealCommand", ...params}`;
/// - `Iterable` → JSON array (a trailing `{"$truncated": "items", "omitted":
///   n}` marker when capped, with `omitted` only for lists and sets whose
///   length does not require traversing the iterable);
/// - `Map` → `{"$type": "Map", ...entries}` for string keys,
///   `{"$type": "Map", "$entries": [[k, v], ...]}` otherwise;
/// - an object exposing `toJson()` → its map spread under `"$type"` (or
///   `{"$type", "$value"}` when `toJson` returns a non-map);
/// - anything else → `{"$type": runtimeType, "$repr": toString()}`.
///
/// Beyond [maxDepth], a container becomes `{"$type": ..., "$truncated":
/// "depth"}`; a redacted key's value becomes `{"$redacted": true}`.
class const ValueEncoder({
  /// Maximum nesting depth encoded before truncation.
  final int maxDepth = 8,

  /// Maximum number of elements encoded per collection.
  final int maxItems = 200,

  /// Maximum length of an encoded string; longer strings end with `…`.
  final int maxStringLength = 2000,

  /// Maximum length of an encoded stack trace.
  final int maxStackTraceLength = 4000,

  /// Keys whose values are replaced by `{"$redacted": true}`, matched
  /// case-insensitively against [defaultRedactedKeys] by default.
  final Set<String> redactedKeys = defaultRedactedKeys,
}) {
  /// Encodes any value.
  Object? encode(Object? value) => _encode(value, 0);

  /// Encodes a field map (message params, custom event data, `toJson`
  /// output): values are encoded, keys named like secrets are redacted.
  Map<String, Object?> encodeFields(Map<String, Object?> fields) =>
      _encodeFields(fields, 0);

  /// Encodes a stack trace as a bounded string.
  String? encodeStackTrace(StackTrace? stackTrace) {
    if (stackTrace == null) return null;
    return _truncate(stackTrace.toString(), maxStackTraceLength);
  }

  bool _isRedacted(String key) => redactedKeys.contains(key.toLowerCase());

  Map<String, Object?> _encodeFields(Map<Object?, Object?> fields, int depth) {
    final out = <String, Object?>{};
    var count = 0;
    for (final entry in fields.entries) {
      if (count++ >= maxItems) {
        out[r'$truncated'] = 'items';
        out['omitted'] = fields.length - maxItems;
        break;
      }
      final key = entry.key.toString();
      out[key] = _isRedacted(key)
          ? const {r'$redacted': true}
          : _encode(entry.value, depth + 1);
    }
    return out;
  }

  Object? _encode(Object? value, int depth) {
    switch (value) {
      case null:
        return null;
      case bool():
        return value;
      case num():
        if (value is double && !value.isFinite) {
          return {r'$type': 'double', r'$repr': value.toString()};
        }
        return value;
      case String():
        return _truncate(value, maxStringLength);
      case Enum():
        return {r'$type': _typeName(value), r'$repr': value.name};
      case DateTime():
        return {r'$type': 'DateTime', r'$repr': value.toIso8601String()};
      case Duration():
        return {r'$type': 'Duration', r'$repr': value.toString()};
      case Uri():
        return {r'$type': 'Uri', r'$repr': value.toString()};
      case StackTrace():
        return {
          r'$type': 'StackTrace',
          r'$repr': _truncate(value.toString(), maxStackTraceLength),
        };
    }
    if (depth >= maxDepth) {
      return {r'$type': _typeName(value), r'$truncated': 'depth'};
    }
    switch (value) {
      case AsyncData<Object?>(value: final data):
        return {r'$type': _typeName(value), 'value': _encode(data, depth + 1)};
      case AsyncLoading<Object?>(:final previous):
        return {
          r'$type': _typeName(value),
          'previous': _encode(previous, depth + 1),
        };
      case AsyncError<Object?>(
        :final error,
        :final stackTrace,
        :final previous,
      ):
        return {
          r'$type': _typeName(value),
          'error': _encode(error, depth + 1),
          'stackTrace': encodeStackTrace(stackTrace),
          'previous': _encode(previous, depth + 1),
        };
      case Command<Object?>(:final params):
        return {r'$type': _typeName(value), ..._encodeFields(params, depth)};
      case Query<Object?>(:final params):
        return {r'$type': _typeName(value), ..._encodeFields(params, depth)};
      case Map<Object?, Object?>():
        if (value.keys.every((k) => k is String)) {
          return {r'$type': 'Map', ..._encodeFields(value, depth)};
        }
        final entries = <List<Object?>>[];
        var count = 0;
        for (final entry in value.entries) {
          if (count++ >= maxItems) break;
          entries.add([
            _encode(entry.key, depth + 1),
            _encode(entry.value, depth + 1),
          ]);
        }
        return {
          r'$type': 'Map',
          r'$entries': entries,
          if (value.length > maxItems) ...{
            r'$truncated': 'items',
            'omitted': value.length - maxItems,
          },
        };
      case Iterable<Object?>():
        final out = <Object?>[];
        var count = 0;
        for (final item in value) {
          if (count++ >= maxItems) {
            out.add({
              r'$truncated': 'items',
              // A lazy iterable's length can traverse it again or never
              // terminate. Only eager collections have a known count.
              if (value is List<Object?> || value is Set<Object?>)
                'omitted': value.length - maxItems,
            });
            break;
          }
          out.add(_encode(item, depth + 1));
        }
        return out;
    }
    // Duck-typed `toJson()` (json_serializable, freezed, hand-written).
    final json = _tryToJson(value);
    if (json != null) {
      final (:found, :result) = json;
      if (found) {
        if (result is Map<Object?, Object?>) {
          return {r'$type': _typeName(value), ..._encodeFields(result, depth)};
        }
        return {
          r'$type': _typeName(value),
          r'$value': _encode(result, depth + 1),
        };
      }
    }
    return {
      r'$type': _typeName(value),
      r'$repr': _truncate(_safeToString(value), maxStringLength),
    };
  }

  /// Calls `value.toJson()` if the object has one. `found` is false when
  /// the method does not exist; a `toJson` that throws is treated the same
  /// (the fallback representation is used).
  ({bool found, Object? result})? _tryToJson(Object value) {
    try {
      // ignore: avoid_dynamic_calls — duck typing is the point.
      final result = (value as dynamic).toJson();
      return (found: true, result: result);
    } on NoSuchMethodError {
      return (found: false, result: null);
    } catch (_) {
      return (found: false, result: null);
    }
  }

  static String _safeToString(Object value) {
    try {
      return value.toString();
    } catch (error) {
      return '<toString() threw $error>';
    }
  }

  static String _typeName(Object value) {
    final name = value.runtimeType.toString();
    // Dart's private implementation types (`_Map`, `_GrowableList`...) say
    // nothing useful; strip the leading underscore so the viewer shows the
    // interface name.
    return name.startsWith('_') ? name.substring(1) : name;
  }

  static String _truncate(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';
}
