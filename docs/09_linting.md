# Linting

`chassis_lint` adds **twenty-three warning rules** to the Dart analyzer. They report architecture mistakes in the IDE and in `dart analyze` / `flutter analyze`: missing error paths, repositories or `await` in ViewModels, run keys shared across result types or by overlapping optimistic runs, dispatches in widgets, a mediator held or called outside ViewModels, mutable messages, messages whose `params` miss a field or compare by identity, handler naming, and test wiring.

Use the linter while writing code, the [generator](03_code_generation.md) to validate handler wiring, and [telemetry](07_telemetry.md) to understand runtime behavior. Each catches a different class of problem.

## Enable the plugin

This checkout requires a Flutter SDK with **Dart 3.13 or later**. The plugin uses the analysis server's native plugin system. Configure it in the top-level `plugins:` section of `analysis_options.yaml`.

`chassis_lint` currently has `publish_to: none`; use a **path to a local Chassis checkout**. For an app next to that checkout:

```text
workspace/
  my_app/
    analysis_options.yaml
  chassis/
    chassis_lint/
```

```yaml
# my_app/analysis_options.yaml
include: package:flutter_lints/flutter.yaml

plugins:
  chassis_lint:
    path: ../chassis/chassis_lint
```

Adjust the path relative to `analysis_options.yaml`. The [todo example](https://github.com/pierremrtn/chassis/blob/main/examples/todo/analysis_options.yaml) uses `../../chassis_lint`. Keep your existing analyzer and lint configuration when adding `plugins:`; the plugin does not need a `custom_lint` command or an entry in your app's `dev_dependencies`.

All twenty-three rules are enabled when the plugin is listed:

```bash
flutter analyze
```

If the IDE has not picked up a newly added plugin, restart its Dart analysis server. A plugin-resolution error is a setup failure, not a clean analysis result.

## What the diagnostics mean

| Example diagnostic | Fix |
|---|---|
| `chassis_visible_error_path` | Give `run` / `read` / `watch` an `onState` or `onError` callback so failures reach the UI |
| `chassis_no_await_in_view_model` | Keep the ViewModel method synchronous; move multi-step business logic into a handler |
| `chassis_no_repository_in_view_model` | Dispatch a typed command/query instead of calling the repository from the ViewModel |
| `chassis_no_dispatch_in_widget` | Call a ViewModel method from the widget |
| `chassis_message_shape` | Declare a concrete message as a `final class` with final fields |
| `chassis_message_params` | Override `params` and return every field: it is the message's identity, so without it two messages of the same class compare equal whatever they carry. Give its values value equality — a type with `==`, or its identifying fields — or two equal messages compare unequal |
| `chassis_run_key_result_type` | Give runs of different result types distinct keys: runs sharing a key hand their result to one another |
| `chassis_optimistic_key` | Pass a key naming what the optimistic run writes (`key: (ToggleTodoCommand, id)`) or use `RunPolicy.droppable()`: runs pending on one key share one rollback record |
| `chassis_no_mediator_dependency` | Take the mediator out of the class: only ViewModels dispatch. Compose repositories in one handler, and share logic through a service that does not hold the mediator |
| `chassis_view_model_testing_seam` | Forward `{super.mediator}` so a test can inject a `TestMediator` |
| `chassis_no_initialize_in_tests` | Inject the test mediator into the ViewModel rather than installing a global one |

The [package README](https://github.com/pierremrtn/chassis/tree/main/chassis_lint#the-catalog) lists every rule. The [coding rules](coding_rules.md) explain their architectural intent.

For example, a success-only callback hides failures:

```dart
// BAD: failures have no UI path.
void save() => run(
      SaveTodoCommand(title),
      onSuccess: (_) => sendEvent(TodoSaved()),
    );

// GOOD: the error path stays visible.
void save() => run(
      SaveTodoCommand(title),
      onSuccess: (_) => sendEvent(TodoSaved()),
      onError: (error, stack) => sendEvent(SaveFailed(error)),
    );
```

`onState` is another way to satisfy this rule: it receives loading, data, and error transitions. `onSuccess` and `onError` are additional callbacks, so adding one does not replace `onState`.

## Configure exceptions

Disable a rule for the package under the plugin's `diagnostics:` key:

```yaml
plugins:
  chassis_lint:
    path: ../chassis/chassis_lint
    diagnostics:
      chassis_view_model_testing_seam: false
```

For a narrow exception, use a suppression naming both the plugin and the rule, and document the reason:

```dart
// ignore: chassis_lint/chassis_no_await_in_view_model
```

An agent should normally fix the underlying structure instead of adding suppressions to make analysis pass.

## Run in CI

Ensure the local Chassis checkout exists at the configured path, then run the analyzer and the app's tests:

```bash
flutter analyze --fatal-infos
flutter test
```

For a pure Dart package, use `dart analyze --fatal-infos` and `dart test`. Plugin warnings fail analysis by default; `--fatal-infos` also fails on informational diagnostics from other rules. Run code generation when messages or handler wiring change.

The linter does not replace the compiler or generator. Message inheritance is enforced by Dart, missing or duplicate handlers are build errors, and handler/middleware dispatch restrictions are checked during generation. Runtime questions such as whether `droppable` is appropriate for a particular action require tests and the [agent debugging workflow](08_agent_debugging.md).
