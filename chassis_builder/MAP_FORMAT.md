# chassis static map — version 1

`chassis_map.json` is the architectural map of a chassis app, derived from
its code by the opt-in `chassis_map` builder of `chassis_builder`. The
chassis viewer renders it as the **Map** band and overlays the runtime trace
on it: every edge is `inferred` until a dispatch confirms it, and an
observed edge absent from the map is `runtime-only` — a blind spot of the
static analysis worth a look.

## Enable

```yaml
# build.yaml of the app
targets:
  $default:
    builders:
      chassis_builder:chassis_map:
        enabled: true
```

`dart run build_runner build` writes `chassis_map.json` at the package
root and the same map as a Dart constant in `lib/chassis_map.g.dart`.
Commit both deterministic outputs and regenerate them when wiring changes.

Pass the constant to the recorder in debug builds:

```dart
import 'package:my_app/chassis_map.g.dart';

final telemetry = TelemetryRecorder(
  sinks: [if (kDebugMode) LiveSink.localhost()],
  staticMap: kDebugMode ? chassisMap : null,
);
```

The map travels in the session's initialization header over WebSocket and
stays in saved traces. Each connected app carries its own map; the viewer
can be launched from any directory where the CLI is available. No Flutter
asset declaration or runtime filesystem access is needed, including on web.

For older apps and standalone inspection, the viewer still discovers
`./chassis_map.json`, accepts `--map path/to/chassis_map.json`, and allows
manual import. An embedded session map takes precedence over that fallback.

## Document

```json
{
  "format": "chassis-map",
  "version": 1,
  "package": "evolveme",
  "nodes": [ ...Node ],
  "edges": [ ...Edge ]
}
```

Compatibility follows the trace format's rule: additive fields and kinds
do not bump `version`; readers ignore what they do not know.

## Nodes

| field | type | meaning |
|---|---|---|
| `id` | string | `vm:<Type>`, `msg:<Type>`, `handler:<Type>`, `port:<Type>`, `impl:<Type>` — the same ids the viewer derives from a trace, which is what lets the two merge |
| `kind` | `viewModel` \| `command` \| `readQuery` \| `watchQuery` \| `handler` \| `port` \| `implementation` | |
| `name` | string | the Dart class name |
| `feature` | string? | the `<feature>` of `lib/features/<feature>/...` (also `feature/`, `modules/`, `module/`); absent otherwise |
| `stateType`, `eventType` | string? | ViewModels: the `State`/`Event` type arguments of `ViewModel<State, Event>` |
| `resultType` | string? | messages: `R` of `Command<R>` / `ReadQuery<R>` / `WatchQuery<R>` |
| `source` | `{file, line?}`? | `lib/...` path relative to the package, 1-based line of the declaration. For a message or port declared in another package: its `package:` URI, no line |

## Edges

| kind | from → to | how it is found |
|---|---|---|
| `dispatches` | `vm:` → `msg:` | a `Command`/`ReadQuery`/`WatchQuery` is **constructed** anywhere in the ViewModel's body (constructor, methods, closures). More robust than matching `run`/`read`/`watch` call sites: the message is what crosses the mediator, however it gets there |
| `handledBy` | `msg:` → `handler:` | `@chassisHandler` class implementing `CommandHandler<M, R>` / `ReadHandler<M, R>` / `WatchHandler<M, R>` |
| `dependsOn` | `handler:` → `port:` | every constructor parameter type of the handler (the generated mediator's dependency manifest) |
| `implementedBy` | `port:` → `impl:` | a concrete class of the package whose supertypes include the port |

No provenance on the wire: a map edge is `inferred` by definition; the
viewer computes `confirmed` / `runtime-only` against the session.

## What is deliberately not here

- Anything inside a handler: the map shows wiring, the diff shows logic.
- Repository-to-repository subscriptions and other runtime-only traffic:
  they appear on the viewer as `runtime-only` edges when instrumented, or
  not at all. The map never guesses.
- Per-instance data: ViewModel instances, counts, and timings come from
  the trace.
