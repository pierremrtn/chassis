import 'package:build/build.dart';
import 'package:source_gen/source_gen.dart';

import 'src/generator.dart';
import 'src/map_builder.dart';

export 'src/generator.dart' show ChassisGenerator;
export 'src/map_builder.dart' show ChassisMapBuilder, chassisMapFormatVersion;

/// Builder factory for the chassis mediator generator.
///
/// Generates `<file>.chassis.dart` next to any library annotated with
/// `@ChassisApp`. Libraries declaring a `@chassisModule` class are validated
/// but generate nothing: modules only mark a package's handler barrel for
/// cross-package discovery.
Builder chassisBuilder(BuilderOptions options) => LibraryBuilder(
  const ChassisGenerator(),
  generatedExtension: '.chassis.dart',
  header:
      '$defaultFileHeader\n'
      '// ignore_for_file: implementation_imports\n',
);

/// Builder factory for the static architectural map (`chassis_map.json`
/// and the importable `lib/chassis_map.g.dart` constant),
/// consumed by the chassis viewer. Opt-in — see [ChassisMapBuilder].
Builder chassisMapBuilder(BuilderOptions options) => const ChassisMapBuilder();
