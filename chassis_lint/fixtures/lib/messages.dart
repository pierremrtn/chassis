// Messages are declared in Dart 3.13 primary-constructor (header) form on
// purpose: the plugin's analyzer must parse the syntax the rest of chassis
// is written in — the limitation that killed the custom_lint incarnation.
//
// These are the GOOD messages shared by the other fixtures: final,
// immutable, and named after the house patterns.
import 'package:chassis/chassis.dart';

final class SaveTodoCommand(final String title) extends Command<String> {
  @override
  Map<String, Object?> get params => {'title': title};
}

final class LoadTodosQuery() extends ReadQuery<List<String>>;

final class WatchTodosQuery() extends WatchQuery<List<String>>;
