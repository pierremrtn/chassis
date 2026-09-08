import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/src/server/session_summary.dart';
import 'package:chassis_telemetry/trace.dart';
import 'package:path/path.dart' as p;

/// Trace files the viewer can open: the recordings directory (where the
/// server persists live sessions, `~/.chassis/traces` by default) plus any
/// files given explicitly on the command line.
///
/// Summaries are computed by reading each file once and cached by
/// modification time and size.
class TraceStore {
  TraceStore({
    required this.directory,
    List<File> files = const [],
    this.retention = const Duration(days: 30),
  }) : _extraFiles = [for (final f in files) f.absolute];

  /// Where live sessions are persisted and recordings are listed from.
  /// Null disables both.
  final Directory? directory;

  /// Recordings older than this are deleted by [prune].
  final Duration retention;

  final List<File> _extraFiles;
  final Map<String, _IndexedFile> _index = {};

  /// The file extensions recognized as traces.
  static const List<String> extensions = [
    '.chassis-trace.ndjson',
    '.chassis-trace.json',
  ];

  static bool isTraceFile(String path) =>
      extensions.any((ext) => path.endsWith(ext));

  /// The file id for a path — stable across listings.
  static String idFor(File file) => 'file:${p.basename(file.path)}';

  /// A fresh file for a live session, named after its start time and app.
  File fileFor(TraceHeader header) {
    final dir = directory;
    if (dir == null) {
      throw StateError('no recordings directory configured');
    }
    final stamp = header.startedAt
        .toUtc()
        .toIso8601String()
        .replaceAll(':', '')
        .replaceAll('-', '')
        .split('.')
        .first;
    final app = (header.app ?? 'app').replaceAll(
      RegExp(r'[^A-Za-z0-9_-]'),
      '_',
    );
    final short = header.id.length > 8 ? header.id.substring(0, 8) : header.id;
    return File(
      p.join(dir.path, '${stamp}_${app}_$short.chassis-trace.ndjson'),
    );
  }

  /// Lists every known trace file, newest first. [exclude] hides files
  /// (the ones a live session is currently writing).
  Future<List<SessionSummary>> list({Set<String> exclude = const {}}) async {
    final files = <File>[..._extraFiles, ...await _directoryFiles()];
    final seen = <String>{};
    final summaries = <SessionSummary>[];
    for (final file in files) {
      if (!seen.add(file.path) || exclude.contains(file.path)) continue;
      final summary = await _summarize(file);
      if (summary != null) summaries.add(summary);
    }
    summaries.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return summaries;
  }

  /// Resolves a file id from [list] back to its file.
  Future<File?> fileById(String id) async {
    for (final file in [..._extraFiles, ...await _directoryFiles()]) {
      if (idFor(file) == id) return file;
    }
    return null;
  }

  /// Deletes recordings older than [retention] from [directory].
  Future<int> prune({DateTime? now}) async {
    final dir = directory;
    if (dir == null || !await dir.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(retention);
    var deleted = 0;
    await for (final entity in dir.list()) {
      if (entity is! File || !isTraceFile(entity.path)) continue;
      final stat = await entity.stat();
      if (stat.modified.isBefore(cutoff)) {
        await entity.delete();
        _index.remove(entity.path);
        deleted++;
      }
    }
    return deleted;
  }

  Future<List<File>> _directoryFiles() async {
    final dir = directory;
    if (dir == null || !await dir.exists()) return const [];
    return [
      await for (final entity in dir.list())
        if (entity is File && isTraceFile(entity.path)) entity.absolute,
    ];
  }

  Future<SessionSummary?> _summarize(File file) async {
    final FileStat stat;
    try {
      stat = await file.stat();
    } catch (_) {
      return null;
    }
    final cached = _index[file.path];
    if (cached != null &&
        cached.modified == stat.modified &&
        cached.size == stat.size) {
      return cached.summary;
    }
    final summary = await summarizeFile(file);
    if (summary != null) {
      _index[file.path] = _IndexedFile(
        summary: summary,
        modified: stat.modified,
        size: stat.size,
      );
    }
    return summary;
  }

  /// Reads a trace file and summarizes it. Returns null when the file is
  /// not a readable trace.
  static Future<SessionSummary?> summarizeFile(File file) async {
    try {
      final content = await file.readAsString();
      final trace = TraceCodec.decode(content);
      final header = trace.header;
      return SessionSummary(
        id: idFor(file),
        source: 'file',
        live: false,
        app: header.app,
        environment: header.environment,
        device: header.device,
        platform: header.platform,
        startedAt: header.startedAt,
        eventCount: trace.events.length,
        durationUs: trace.events.isEmpty ? 0 : trace.events.last.t,
        fileName: p.basename(file.path),
        path: file.path,
      );
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  /// The MIME type to serve a trace file with.
  static String contentTypeFor(String path) =>
      path.endsWith('.ndjson') ? 'application/x-ndjson' : 'application/json';

  /// Encodes a summary list for `/api/sessions`.
  static String encodeList(List<SessionSummary> sessions) =>
      jsonEncode([for (final s in sessions) s.toJson()]);
}

class const _IndexedFile({
  required final SessionSummary summary,
  required final DateTime modified,
  required final int size,
});
