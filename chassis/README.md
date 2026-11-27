# Chassis 🏎️

[![pub package](https://img.shields.io/pub/v/chassis.svg)](https://pub.dev/packages/chassis)
[![CI](https://github.com/pierremrtn/chassis/actions/workflows/ci.yaml/badge.svg)](https://github.com/pierremrtn/chassis/actions/workflows/ci.yaml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](https://github.com/pierremrtn/chassis/blob/main/LICENSE)

An opinionated architecture framework for Flutter.

<p align="left">
  <img src="https://raw.githubusercontent.com/pierremrtn/chassis/main/docs/assets/drake.jpg" width="420" alt="Drake meme — rejecting: State Management Package; approving: Architecture Framework">
</p>

Chassis provides a rigid structure for your apps so you can stop worrying about architecture and focus on writing code that matters. Because this structure is enforced by the framework rather than by convention, it prevents architectural drift as your codebase grows, without relying on developer discipline.

Chassis is built for the AI era. Its strictness naturally acts as rails for coding agents, and it ships with ready-to-use [AI skills](#built-for-the-ai-era).

## Overview

Chassis combines MVVM, command-query separation, and the mediator pattern. Its three core packages are:

* **[chassis](https://pub.dev/packages/chassis)** — pure Dart primitives: commands, queries, handlers, and the mediator
* **[chassis_flutter](https://pub.dev/packages/chassis_flutter)** — a powerful ViewModel class and reactive widgets to connect your business logic to the widget tree
* **[chassis_builder](https://pub.dev/packages/chassis_builder)** — generates the app mediator and verifies at build time that every message has a handler

The same structure makes the app observable and gives coding agents a way to investigate failures:

| Tool | What it gives you |
|---|---|
| **[chassis_telemetry](https://pierremrtn.github.io/chassis/07_telemetry/)** | Typed traces of dispatches, policy decisions, results, state changes, watch streams, and uncaught errors |
| **[Chassis viewer](https://pierremrtn.github.io/chassis/07_telemetry/#inspect-a-session)** | An architecture map, timeline, event inspector, and before/after state diffs for live apps and recordings |
| **[Query CLI](https://pierremrtn.github.io/chassis/08_agent_debugging/)** | The same evidence in the terminal: locate a failing flow, inspect its state, and find its source file |
| **[chassis_lint](https://pierremrtn.github.io/chassis/09_linting/)** | Twenty-three analyzer rules that catch architecture mistakes in the editor and CI |

To learn more, visit the **[documentation](https://pierremrtn.github.io/chassis/)**.

## How is this different from Bloc or Riverpod?

State management packages provide tools to manage state, but they are generally flexible and unopinionated. They do not enforce a particular architecture by design. Chassis is the exact opposite: it promotes a single, strict architecture. This design choice allows the framework to provide APIs optimized for this specific structure. By working with the framework rather than fighting it, you prevent architectural drift without relying solely on developer discipline.

## See what your app is doing

The viewer connects ViewModels to the messages they dispatch and the handlers that run them. Select a failure to inspect its causal chain, or a state change to see exactly which fields changed. The CLI exposes the same trace to a coding agent.

![Chassis viewer architecture map showing ViewModels, messages, and handlers](https://raw.githubusercontent.com/pierremrtn/chassis/main/docs/assets/viewer/overview.jpg)

![Chassis viewer Debug mode showing errors, concurrent flows, and a selected failure's causal chain](https://raw.githubusercontent.com/pierremrtn/chassis/main/docs/assets/viewer/debug-errors.jpg)

*Captured from the current viewer with its bundled sample trace (recorded demo data).*

[Set up telemetry and the viewer](https://pierremrtn.github.io/chassis/07_telemetry/) · [Debug with an agent](https://pierremrtn.github.io/chassis/08_agent_debugging/) · [Enable the linter](https://pierremrtn.github.io/chassis/09_linting/)

Once telemetry is wired into the app, run these commands from its root:

```bash
# Terminal 1: keep the viewer server running.
dart run chassis_devtools:viewer

# Terminal 2: with the app running, inspect its trace.
dart run chassis_devtools:query overview
dart run chassis_devtools:query errors
```

The [todo example](https://github.com/pierremrtn/chassis/tree/main/examples/todo) already includes telemetry, the static architecture map, and the linter. You can also open **Open the sample trace** on the viewer's home screen without running an app.

## Chassis at a glance

Chassis embraces architectural purity. It does require more boilerplate than most state management packages. But you aren't supposed to write this boilerplate by hand. Modern LLMs will generate it effortlessly.

Business logic is written as command and query handlers. Commands and queries are pure Dart objects dispatched by the UI: they carry the parameters the handler needs to apply your business logic.

```dart
final class CreateUserCommand({
  required final String name,
  required final String email,
}) extends Command<User>;

@chassisHandler
class CreateUserHandler(final UserRepository _repository)
    implements CommandHandler<CreateUserCommand, User> {
  // Trivial here — a real handler might validate input, coordinate
  // several repositories, or enforce business rules.
  @override
  Future<User> run(CreateUserCommand command) =>
      _repository.create(command.name, command.email);
}
```

`@chassisHandler` registers the handler in a generated mediator: a single interception point for middlewares like logging and crash reporting. The generator also verifies the wiring — a command or query with no handler fails the build at its declaration site, so an unhandled message can never reach runtime.

On the UI side, a `ViewModel` holds an immutable state, dispatches command and query objects through the mediator installed once in `main()` with `Chassis.initialize(AppMediator(...))`, and offers an event channel for one-time notifications like snackbars and navigation. ViewModels depend only on the message types, never on the generated mediator class. Asynchronous state fields are typed `Async<T>`, a sealed type covering loading, data, and error:

```dart
class UserViewModel extends ViewModel<UserState, UserEvent> {
  UserViewModel({super.mediator}) : super(const UserState());

  void createUser(String name, String email) => run(
        CreateUserCommand(name: name, email: email),
        onState: (user) => setState(state.copyWith(user: user)),
        onSuccess: (_) => sendEvent(UserCreatedEvent()),
      );
}
```

`run` reports the whole lifecycle as `Async<T>` states, so there are no hand-written `isLoading` flags or try/catch blocks — and no forgotten error path: `onState` fires for every transition (loading, data, error), while `onSuccess` and `onError(error, stack)` are additive conveniences on top of it. `read` and `watch` offer the same contract for one-shot and reactive queries, and a `RunPolicy` decides how concurrent dispatches interact (debounced, restartable, etc).

In the widget tree, `context.select` subscribes the widget to exactly the field it renders, and since `Async<T>` is sealed, a `switch` expression covers every state with compiler-checked exhaustiveness. Chassis also provides various widgets for more complex scenarios.

```dart
Widget build(BuildContext context) {
  final user = context.select((UserViewModel vm) => vm.state.user);
  return switch (user) {
    AsyncLoading() => const CircularProgressIndicator(),
    AsyncError(:final error) => Text('Error: $error'),
    AsyncData(value: final user?) => Text('Created ${user.name}'),
    AsyncData() => const Text('No user yet'),
  };
}
```

The **[Quick Start](https://pierremrtn.github.io/chassis/00_quick_start/)** walks through the rest: installation, queries, generating the mediator, and reacting to ViewModel events.

## Built for the AI era

AI agents work better when code is structured into small, modular pieces with single responsibilities. Chassis enforces this structure: there is only one correct way to add a feature, and the framework is designed to keep responsibilities from leaking across layers.

Adding a feature always touches the same files in the same order: a command, a handler, a ViewModel method. Agents produce small, predictable diffs — and so do humans.

Agents can also inspect the running app through `dart run chassis_devtools:query`: place a cursor, reproduce the symptom, inspect the dispatch chain and state diff, locate the source, and verify the fix. The [agent debugging guide](https://pierremrtn.github.io/chassis/08_agent_debugging/) walks through that loop.

The framework ships with ready-to-use AI skills to guide agents when working with Chassis:

* **chassis-debug-live** — investigate live apps and recorded traces through the query CLI
* **chassis-test-view-model** — reproduce dispatch, state, and concurrency behavior with `TestMediator`
* **chassis-create-command** — write operations as a `Command` + `CommandHandler` pair
* **chassis-create-read-query** — one-time fetches as a `ReadQuery` + `ReadHandler` pair
* **chassis-create-watch-query** — reactive subscriptions as a `WatchQuery` + `WatchHandler` pair
* **chassis-register-handler-with-codegen** — `@chassisHandler` registration, plus every build error the generator can raise
* **chassis-create-view-model** — designing `ViewModel<State, Event>`: state, events, `run` and `watch`
* **chassis-consume-view-model** — providing and reading ViewModels: `ViewModelProvider`, `context.select`
* **chassis-render-async-state** — rendering `Async<T>`, including anti-flicker with `AsyncBuilder`
* **chassis-handle-view-model-events** — one-time UI side effects: snackbars, navigation, dialogs
* **chassis-handle-errors** — the error strategy end-to-end, from repositories to the UI
* **chassis-organize-feature** — file layout, modules, and the multi-package split
* **chassis-bootstrap-app** — wiring the composition root: `@ChassisApp`, mediator construction, root widget tree
* **chassis-write-handler-test** — unit-testing handlers with mocked repositories, no Flutter required

Install them with:

```bash
dart run chassis:install_skills
```

By default, skills install into `.claude/skills/` for Claude Code; pass a target directory for any other agent. They come from the chassis package you depend on, so they always match your version (re-run after upgrading).

## When to use Chassis

Chassis shines where architectural consistency is a primary requirement: large teams, complex applications, long-lived codebases and teams relying on AI agents, which benefit from a rigid, verifiable structure. Chassis asks for more upfront structure than unopinionated state management but it pays back in long-term maintainability.

## Community & Support

* **Issues**: [GitHub Issues](https://github.com/pierremrtn/chassis/issues)
* **Discussions**: [GitHub Discussions](https://github.com/pierremrtn/chassis/discussions)

## License

Chassis is released under the MIT License. See [LICENSE](https://github.com/pierremrtn/chassis/blob/main/LICENSE) for details.
