# chassis_lint

An [analyzer plugin](https://dart.dev/tools/analysis#plugins) enforcing the
chassis doctrine at analysis time — in the IDE, in `dart analyze`, and in CI.
Twenty-three warning rules, all enabled by default when the plugin is listed.

## Install and configure

The current package requires **Dart 3.13+** and is marked `publish_to: none`.
Use a local Chassis checkout; the plugin is configured in
`analysis_options.yaml`, relative to that file:

```yaml
# App next to a checkout named chassis/:
# workspace/my_app/analysis_options.yaml
# workspace/chassis/chassis_lint/
include: package:flutter_lints/flutter.yaml

plugins:
  chassis_lint:
    path: ../chassis/chassis_lint
```

Inside this repository, the [todo example](../examples/todo/analysis_options.yaml)
uses `path: ../../chassis_lint`. Keep your existing analysis options when adding
the top-level `plugins:` section. There is no `custom_lint` command to run or
plugin dependency to add to the app's `pubspec.yaml`.

```bash
flutter analyze
# CI: fail on informational diagnostics too.
flutter analyze --fatal-infos
```

All twenty-three warning rules are enabled by default. Diagnostics appear in the
IDE and `dart analyze` / `flutter analyze`; restart the IDE's Dart analysis
server if it has not picked up the plugin. A plugin-resolution failure needs
to be fixed before relying on the analysis result.

Disable individual rules under `diagnostics:`:

```yaml
plugins:
  chassis_lint:
    path: ../chassis/chassis_lint
    diagnostics:
      chassis_view_model_testing_seam: false
```

For a narrow exception, suppression comments name the plugin and the rule:

```dart
// ignore: chassis_lint/chassis_no_await_in_view_model
```

Prefer fixing the architectural issue and explain any intentional suppression.
The [linting guide](https://pierremrtn.github.io/chassis/09_linting/) covers CI
setup and how these checks complement code generation and runtime debugging.

## The rules

Each rule mechanizes a DO/DON'T from [the coding rules](https://pierremrtn.github.io/chassis/coding_rules/). Three examples
in full, then the catalog.

### `chassis_visible_error_path`

`run()` / `read()` / `watch()` on a `ViewModel` must include `onState` or
`onError` among their named arguments. The callback contract is additive —
`onState` fires for every transition and `onSuccess`/`onData`/`onError` are
conveniences on top — so a dispatch with `onSuccess` or `onData` alone (or no
callbacks) covers the success path only: its failures land nowhere. For
`watch()` that is every error of the stream — its runtime assert only checks
that *some* callback was given.

```dart
// BAD — failures are invisible.
void save() => run(SaveTodoCommand(title), onSuccess: (todo) => ...);

// GOOD — onError (or onState) covers the error path.
void save() => run(
      SaveTodoCommand(title),
      onSuccess: (todo) => ...,
      onError: (error, stack) => sendEvent(SaveFailed(error)),
    );
```

### `chassis_no_await_in_view_model`

ViewModels are await-free: every `await` expression, and every
`async`/`async*` modifier on an instance method, is flagged inside a
`ViewModel` subclass. Platform interactions belong in the widget; multi-step
logic belongs in a handler.

```dart
// BAD
Future<void> refresh() async {
  await read(LoadTodosQuery(), onState: ...);
}

// GOOD — synchronous, expression-bodied dispatch.
void refresh() => read(LoadTodosQuery(), onState: ...);
```

### `chassis_no_dispatch_in_widget`

Widgets never dispatch: any method invocation whose target's static type is a
"mediator type" — a subtype of chassis's `Mediator`, or a type declared in a
generated `.chassis.dart` library — is flagged inside a class extending
Flutter's `Widget` or `State`. Dispatch belongs to ViewModels.

```dart
// BAD — inside build():
mediator.run(SaveTodoCommand(title));

// GOOD — the widget calls a ViewModel method.
onTap: () => context.read<TodosViewModel>().save(),
```

### The catalog

**ViewModel discipline**

| Rule | Flags |
|---|---|
| `chassis_visible_error_path` | `run()`/`read()`/`watch()` without `onState` or `onError` |
| `chassis_no_await_in_view_model` | `await` or `async` modifiers in a ViewModel |
| `chassis_no_raw_dispatch_in_view_model` | mediator fields or mediator calls in a ViewModel (bypasses `RunPolicy` and the `Async` lifecycle) |
| `chassis_no_repository_in_view_model` | `*Repository`-typed fields or constructor parameters in a ViewModel |
| `chassis_no_manual_subscription_in_view_model` | `Stream.listen` in a ViewModel — `watch()` owns the subscription lifecycle |
| `chassis_view_model_testing_seam` | a direct `ViewModel` subclass whose constructor does not forward `{super.mediator}` |
| `chassis_no_stringified_error` | `error.toString()` / `'$error'` inside an `onError` callback |
| `chassis_run_key_result_type` | `run()`/`read()` calls of one ViewModel sharing an explicit `key:` with different result types — the policies hand one run's result to the other callers on the key, a `CastError` in release |
| `chassis_optimistic_key` | an optimistic `run()`/`read()` with no `key:`, a message built with arguments, and a policy that lets runs overlap (anything but `RunPolicy.droppable()`) — runs pending on one key share one rollback record, so two entities would roll back to each other's data |

**Widget discipline**

| Rule | Flags |
|---|---|
| `chassis_no_dispatch_in_widget` | mediator method calls inside a `Widget`/`State` |
| `chassis_provider_value_with_view_model` | `Provider<VM>.value` — throws at runtime (a ViewModel is a `Listenable`); use `ViewModelProvider<VM>.value` |

**Messages**

| Rule | Flags |
|---|---|
| `chassis_message_shape` | a concrete message that is not a `final class`, or has non-final fields |
| `chassis_message_naming` | names outside `[Verb][Resource]Command` / `[Get/Find][Resource]Query` / `Watch[Resource]Query` |
| `chassis_message_params` | a concrete message with fields and no `params` override, or a `params` getter that leaves a field out — `params` is the message's identity (`==`), so every instance would compare equal. A secret left out on purpose takes an `// ignore:`. Also a `params` value compared by identity — a class without `==`, a function, or a `List`/`Set`/`Map`/record holding one — which makes equal messages unequal |
| `chassis_no_freezed_message` | `@freezed` on a `Command`/`Query` |

**Handlers**

| Rule | Flags |
|---|---|
| `chassis_handler_naming` | a `@chassisHandler` class not named `<MessageName>Handler` |
| `chassis_handler_stateless` | mutable instance fields in a `@chassisHandler` class |
| `chassis_missing_handler_annotation` | a class implementing a handler interface without `@chassisHandler` |

**Rendering & wiring**

| Rule | Flags |
|---|---|
| `chassis_no_async_fallback` | `asyncValue.valueOrNull ?? fallback` — erases the loading and error states |
| `chassis_no_catch_chassis_error` | `on ChassisError` catch clauses — wiring errors are fixed, not caught |
| `chassis_no_global_mediator` | top-level mediator variables — `Chassis.initialize` is the installation point |
| `chassis_no_mediator_dependency` | outside `test/`: a mediator-typed field or constructor parameter in a class that is neither a ViewModel nor a mediator, and a mediator call inside a handler or a `MediatorMiddleware` — only ViewModels dispatch |
| `chassis_no_initialize_in_tests` | `Chassis.initialize` under `test/` — inject fakes via the `mediator:` parameter |

Rules the doctrine does *not* need: `extends` for messages and `implements`
for handlers are enforced by the compiler (`base`/`interface` class
modifiers), a message without a handler is a chassis_builder build error —
as is a mediator in a handler's own constructor, the one dispatch path the
builder can see (`chassis_no_mediator_dependency` covers the others) — and
package imports under `lib/` are Dart's own `always_use_package_imports`.

## Development notes

The plugin targets the analysis server's native plugin system
(`analysis_server_plugin`, entry point `lib/main.dart`), not custom_lint —
custom_lint's analyzer pin (^8) predates the Dart 3.13 primary-constructor
syntax the rest of chassis is written in. The package is an ordinary member
of the chassis pub workspace; the workspace resolves the analyzer the plugin
compiles against (13.3.0, the floor that parses primary constructors).

Tests are fixture-based: `fixtures/` is a small standalone Flutter package —
written in primary-constructor style on purpose — whose bad code is
annotated with `// expect_lint: <rule>` comments (the diagnostic is expected
on the following line) and whose good code is unannotated. `dart test` runs
`dart analyze --format=machine` in `fixtures/` (both `lib/` and `test/`,
which the tests-only rule needs) with the plugin enabled via a path
reference and asserts that the reported diagnostics and the annotations
match exactly — every annotated lint fired, and nothing else did.
