# chassis_lint

An [analyzer plugin](https://dart.dev/tools/analysis#plugins) enforcing the
chassis doctrine at analysis time — in the IDE, in `dart analyze`, and in CI.
Nineteen warning rules, all enabled by default when the plugin is listed.

## The rules

Each rule mechanizes a DO/DON'T from `docs/coding_rules.md`. Three examples
in full, then the catalog.

### `chassis_visible_error_path`

`run()` / `read()` on a `ViewModel` must include `onState` or `onError` among
their named arguments. The callback contract is additive — `onState` fires
for every transition and `onSuccess`/`onError` are conveniences on top — so a
dispatch with `onSuccess` alone (or no callbacks) covers the success path
only: its failures land nowhere. `watch()` is not checked (it has its own
runtime assert).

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
| `chassis_visible_error_path` | `run()`/`read()` without `onState` or `onError` |
| `chassis_no_await_in_view_model` | `await` or `async` modifiers in a ViewModel |
| `chassis_no_raw_dispatch_in_view_model` | mediator fields or mediator calls in a ViewModel (bypasses `RunPolicy` and the `Async` lifecycle) |
| `chassis_no_repository_in_view_model` | `*Repository`-typed fields or constructor parameters in a ViewModel |
| `chassis_no_manual_subscription_in_view_model` | `Stream.listen` in a ViewModel — `watch()` owns the subscription lifecycle |
| `chassis_view_model_testing_seam` | a direct `ViewModel` subclass whose constructor does not forward `{super.mediator}` |
| `chassis_no_stringified_error` | `error.toString()` / `'$error'` inside an `onError` callback |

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
| `chassis_no_initialize_in_tests` | `Chassis.initialize` under `test/` — inject fakes via the `mediator:` parameter |

Rules the doctrine does *not* need: `extends` for messages and `implements`
for handlers are enforced by the compiler (`base`/`interface` class
modifiers), a message without a handler is a chassis_builder build error,
dispatching from handlers or middleware is rejected at build time, and
package imports under `lib/` are Dart's own `always_use_package_imports`.

## Wiring

Analyzer plugins are configured in `analysis_options.yaml` (top-level
`plugins:` section, at the root of the package or workspace — Dart 3.10+),
not in `pubspec.yaml`:

```yaml
# analysis_options.yaml
plugins:
  chassis_lint: ^0.1.0
```

That's all: the chassis rules are *warning rules*, enabled by default when
the plugin is listed. Individual rules can be turned off (or re-enabled over
an included options file) in the `diagnostics:` section:

```yaml
plugins:
  chassis_lint:
    version: ^0.1.0
    diagnostics:
      chassis_view_model_testing_seam: false
```

Diagnostics appear in the IDE and in `dart analyze` / `flutter analyze`
alike. Suppression comments name the plugin and the rule:

```dart
// ignore: chassis_lint/chassis_no_await_in_view_model
```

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
