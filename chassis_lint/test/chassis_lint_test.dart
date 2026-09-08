import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

/// Verifies the three chassis_lint rules against the `fixtures/` package.
///
/// The fixtures contain bad code annotated with `// expect_lint: <rule>`
/// comments (the diagnostic is expected on the line below the comment) and
/// good code without annotations. The test runs `dart analyze` there with
/// the plugin enabled and matches the machine-format output against the
/// annotations, in both directions:
///
/// - a rule that fails to fire leaves its `expect_lint` unmatched;
/// - a rule that over-fires (or any other diagnostic in the otherwise-clean
///   fixtures) produces an unannotated entry.
///
/// So the sets are equal exactly when every annotated lint fired and nothing
/// else did.
void main() {
  test(
    'dart analyze on fixtures: every expected lint fires, nothing else does',
    () async {
      final fixturesUri = Directory.current.uri.resolve('fixtures/');
      final fixturesPath = fixturesUri.toFilePath();

      // Resolve the fixtures package (no-op when already up to date). The
      // fixtures depend on Flutter, so resolution goes through `flutter`.
      final pubGet = await Process.run('flutter', [
        'pub',
        'get',
      ], workingDirectory: fixturesPath);
      expect(
        pubGet.exitCode,
        0,
        reason:
            'flutter pub get failed in fixtures/:\n'
            '${pubGet.stdout}\n${pubGet.stderr}',
      );

      // Exit code is nonzero when any diagnostic is reported (the expected
      // outcome — the chassis rules are warnings); the assertion below is on
      // the parsed output, not the exit code.
      final result = await Process.run('dart', [
        'analyze',
        '--format=machine',
        '.',
      ], workingDirectory: fixturesPath);

      // Machine format: SEVERITY|TYPE|CODE|PATH|LINE|COL|LENGTH|MESSAGE.
      final actual = <String>{};
      for (final line in const LineSplitter().convert('${result.stdout}')) {
        final parts = line.split('|');
        if (parts.length < 8) continue;
        final code = parts[2].toLowerCase();
        final path = parts[3];
        final lineNumber = parts[4];
        actual.add('$path:$lineNumber:$code');
      }

      final expectLint = RegExp(r'//\s*expect_lint:\s*([a-z_]+)');
      final expected = <String>{};
      for (final directory in const ['lib/', 'test/']) {
        final dir = Directory.fromUri(fixturesUri.resolve(directory));
        for (final file in dir.listSync(recursive: true).whereType<File>()) {
          if (!file.path.endsWith('.dart')) continue;
          final lines = file.readAsLinesSync();
          for (var i = 0; i < lines.length; i++) {
            final match = expectLint.firstMatch(lines[i]);
            if (match == null) continue;
            // The annotation applies to the next line, 1-based.
            expected.add('${file.absolute.path}:${i + 2}:${match[1]}');
          }
        }
      }

      expect(
        actual,
        expected,
        reason:
            'dart analyze diagnostics diverge from the expect_lint '
            'annotations.\nFull analyzer output:\n'
            '${result.stdout}\n${result.stderr}',
      );
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
