import 'dart:convert';
import 'dart:io';

import 'package:chassis_devtools/src/server/marks.dart';
import 'package:chassis_devtools/src/server/session_summary.dart';
import 'package:chassis_trace/chassis_trace.dart';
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
    this.maxRecordings = 30,
    this.maxBytes = 200 * 1024 * 1024,
  }) : _extraFiles = [for (final f in files) f.absolute];

  /// Where live sessions are persisted and recordings are listed from.
  /// Null disables both.
  final Directory? directory;

  /// Recordings older than this are deleted by [prune].
  final Duration retention;

  /// How many recordings [prune] keeps, newest first; 0 for no bound.
  final int maxRecordings;

  /// The total size [prune] keeps the recordings under, oldest deleted
  /// first (the newest one is always kept); 0 for no bound.
  final int maxBytes;

  /// The retention policy, for `/api/health`.
  Map<String, Object?> get policy => {
    'days': retention.inDays,
    'maxRecordings': maxRecordings,
    'maxBytes': maxBytes,
  };

  /// The policy in words: `newest 30 · 200 MB · 30 days`.
  String get policyDescription => [
    if (maxRecordings > 0) 'newest $maxRecordings',
    if (maxBytes > 0) '${maxBytes ~/ (1024 * 1024)} MB',
    '${retention.inDays} days',
  ].join(' · ');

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

  /// Deletes the recordings of [directory] the policy does not keep — older
  /// than [retention], past the newest [maxRecordings], past [maxBytes] in
  /// total (oldest first), or without a single event — and their marks
  /// sidecars. [exclude] spares files (the ones live sessions are
  /// writing). Never throws: a file that cannot be read or deleted is left
  /// alone. Returns how many were deleted.
  Future<int> prune({DateTime? now, Set<String> exclude = const {}}) async {
    final dir = directory;
    if (dir == null || !await dir.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(retention);
    final candidates = <(File, FileStat)>[];
    try {
      await for (final entity in dir.list()) {
        if (entity is! File || !isTraceFile(entity.path)) continue;
        if (exclude.contains(entity.path) ||
            exclude.contains(entity.absolute.path)) {
          continue;
        }
        candidates.add((entity, await entity.stat()));
      }
    } on FileSystemException {
      return 0;
    }
    candidates.sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var deleted = 0;
    var kept = 0;
    var bytes = 0;
    for (final (file, stat) in candidates) {
      kept++;
      bytes += stat.size;
      final drop =
          stat.modified.isBefore(cutoff) ||
          (maxRecordings > 0 && kept > maxRecordings) ||
          (maxBytes > 0 && kept > 1 && bytes > maxBytes) ||
          (await _summarize(file))?.eventCount == 0;
      if (drop && await delete(file)) deleted++;
    }
    return deleted;
  }

  /// Deletes a recording and its marks sidecar. False when it was not there
  /// or could not be deleted.
  Future<bool> delete(File file) async {
    _index.remove(file.path);
    _index.remove(file.absolute.path);
    try {
      final sidecar = MarkStore.sidecarFor(file);
      if (await sidecar.exists()) await sidecar.delete();
      if (!await file.exists()) return false;
      await file.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

  /// Deletes every recording of [directory] but [exclude], with their
  /// sidecars. Returns how many were deleted.
  Future<int> deleteAll({Set<String> exclude = const {}}) async {
    var deleted = 0;
    for (final file in await _directoryFiles()) {
      if (exclude.contains(file.path)) continue;
      if (await delete(file)) deleted++;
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
