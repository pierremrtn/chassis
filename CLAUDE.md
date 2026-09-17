# chassis — agent guide

Opinionated architecture framework for Flutter: MVVM + command-query separation + mediator, enforced by the framework (build-time checks) rather than by convention. Public repo, published on pub.dev. Full docs: `docs/` (mkdocs → https://pierremrtn.github.io/chassis/).

## Layout (pub workspace, root `pubspec.yaml`)

- `chassis/` — pure Dart core: `Command`/`ReadQuery`/`WatchQuery`, handlers, `Mediator` (+ `MediatorMiddleware`, `DispatchContext`), `Async<T>`, `ChassisError`s, logging & crash-reporting middlewares, `testing.dart` (`TestMediator`). Ships `skills/` — the canonical agent skills for apps built on chassis (`dart run chassis:install_skills`).
- `chassis_flutter/` — `ViewModel<State, Event>` (`run`/`read`/`watch` with `RunPolicy`, one-shot events), `Chassis.initialize`, `ViewModelProvider`, `AsyncBuilder`, `EventListener`, and the telemetry observation point `ChassisTelemetry` (`src/telemetry/`).
- `chassis_builder/` — generates the app mediator from `@ChassisApp`/`@chassisModule`/`@chassisHandler`; fails the build on wiring mistakes (unhandled message, duplicate handler, handler depending on the mediator). Single generator: `lib/src/generator.dart`.
- `chassis_lint/` — analyzer plugin with the doctrine rules (visible error paths, await-free ViewModels, dispatch-free widgets).
- `chassis_telemetry/` — `TelemetryRecorder` (the `ChassisTelemetry` impl), `ValueEncoder`, sinks, `Telemetry.log`, **the trace format** (`TRACE_FORMAT.md`, `trace.schema.json`), and **the query layer** `src/query/` (`SessionModel`, `describe`, `diff`, projections `overviewOf`/`eventsWhere`/`chainOf`/`stateOf`/`errorsOf`, `StaticMap` + `buildGraph`, text renderings — the Dart port of `viewer/src/model/*.ts`; both must give the same answers on the fixture). `package:chassis_telemetry/trace.dart` is the Flutter-free entry point for CLIs. Fixture trace regenerated with `UPDATE_FIXTURES=1 flutter test test/fixture_test.dart`.
- `chassis_devtools/` — `LiveSink`, `TraceFileSink`, `DevtoolsServer` (+ session query routes `/api/sessions/:id/{overview,events,dispatches,state,errors,marks}` in `src/server/session_api.dart`, marks sidecar in `marks.dart`), `bin/viewer.dart` (`dart run chassis_devtools:viewer`), `bin/query.dart` (`dart run chassis_devtools:query`, code in `src/cli/`), `bin/replay.dart`. Pure `dart test`. Serves the built UI from `ui/` (git-ignored; `viewer/` builds into it; pub ships it).
- `viewer/` — the web UI (Vite + React + TS + zustand + @xyflow/react). `src/trace/types.gen.ts` is generated from the trace schema (`npm run gen:types`, CI checks freshness). `npm run build` → `chassis_devtools/ui/`.
- `chassis_builder` also ships the opt-in `chassis_map` builder → `chassis_map.json` (`MAP_FORMAT.md`), enabled in `examples/todo/build.yaml`.
- `examples/todo/` — standalone example app. `docs/` — user documentation. `tool/` — CI checks (`check_docs.dart`, `check_skills.sh`). `.github/workflows/ci.yaml` — format, analyze+test per package, example, docs, codegen diff, publish dry-run.

## Conventions

- Dart ^3.13. **Primary constructors** in their field-declaring form are house style (`class Foo({required final String bar})`, `class const Bar(...)`); `dart format` is a CI gate.
- Package imports only (`package:chassis/...`), never relative across packages. Doc comments in English.
- Errors, not exceptions, for wiring mistakes (`ChassisError` subtypes), identically in debug and release. Handlers and middlewares never dispatch (build-enforced).
- Observation points are no-op base classes (`MediatorMiddleware`, `ChassisTelemetry`): implementers override only what they consume; emissions are guarded and never throw into the app.
- Tests mirror the package: `chassis/` → `dart test`; `chassis_flutter/` → `flutter test`; `chassis_builder/` → `dart test` + codegen diff on its examples. Test messages carry their own operation (`IntCommand(action)`) so tests control timing while dispatch stays real.

## Commands

```
dart analyze --fatal-infos chassis chassis_flutter chassis_builder chassis_lint chassis_telemetry chassis_devtools
(cd chassis && dart test) ; (cd chassis_flutter && flutter test) ; (cd chassis_builder && dart test)
(cd chassis_telemetry && flutter test) ; (cd chassis_devtools && dart test)
(cd examples/todo && flutter analyze && flutter test)
(cd viewer && npm run check:types-fresh && npm run validate:fixture && npm test && npm run build)
dart run tool/check_docs.dart ; bash tool/check_skills.sh
```

Run the tool: `dart run chassis_devtools:viewer` (from an app dir: picks up `chassis_map.json`); demo data: `dart run chassis_devtools:replay chassis_telemetry/test/fixtures/sample.chassis-trace.json --speed 0.1 --loop`. Ask a running app or a trace: `dart run chassis_devtools:query [--server URL | --file trace] [--session ID] [--format json] <sessions|overview|events|dispatch|state|errors|map|describe|export|mark>` (`--help` per command; exit codes 0/1/2/3/4 = ok/usage/no server/no session/bad file).

## Internal working docs — local only, never committed

The repo is public. Working documents live at the root and are excluded through `.git/info/exclude` (not `.gitignore`): `TODO.md` (1.0 rework spec), `EVALUATION.md`, `TELEMETRY.md` (telemetry entry point: status, decisions, package plan), `TELEMETRY_VISION.md`, `TELEMETRY_HOOKS.md` (frozen hook boundary — implemented), `TELEMETRY_VIEWER_DESIGN_PROMPT.md`, `TELEMETRY_AGENT_CHANNEL.md` (dev plan of the agent channel — shipped 2026-09-08, definition of done ticked), `TELEMETRY_PROOF_2026-09-08.md` (verbatim transcript of the proof scenario: an agent debugging the todo app through the channel), `chassis_debug_tool/` (viewer design export + screen PNGs). Keep new working docs on that list.

## Status (2026-09-08)

- 1.0 rework (message-direct dispatch) done; history re-cut into thematic commits for publication.
- Telemetry boundary shipped: `DispatchContext` on `Mediator.run/read/watch` and middlewares, `ChassisTelemetry` hooks + `Chassis.initialize(telemetry:)` in chassis_flutter; plus `Mediator.registrations` and the `mediatorInstalled` hook.
- Telemetry tooling shipped (committed 2026-09-08 as thematic commits): `chassis_telemetry`, `chassis_devtools`, `viewer/`, the `chassis_map` builder, docs page `docs/07_telemetry.md`, CI jobs. End-to-end validated (todo app on the iOS simulator → viewer LIVE). Status, decisions, and known limits: `TELEMETRY.md`. `examples/todo/ios/` is still untracked — owner decision.
- **Agent channel shipped (2026-09-08)** — read-only, CLI not MCP: query layer `chassis_telemetry/lib/src/query/` (parity with the viewer's model on the fixture), server routes `/api/sessions/:id/{overview,events(+follow),dispatches,state,errors,marks}`, `dart run chassis_devtools:query`, skill `chassis-debug-live`, `toJson()` on the todo example, docs § Ask. Proof scenario played end to end on the iOS simulator: branch `demo/toggle-does-nothing` (local, two commits: the injected bug, the agent's fix + test), transcript `TELEMETRY_PROOF_2026-09-08.md` — the agent found the cause from the trace alone before opening a source file. Not pushed. Next: generated serialization + `@redacted` (v3), then flight recorder (v4), replay (v5) — see `TELEMETRY.md`.
- `chassis_lint`: native `analysis_server_plugin` with nineteen doctrine rules, workspace member — committed 2026-09-08.
- **Uncaught errors in the trace (committed 2026-09-17, not pushed)**: by default `TelemetryRecorder` chains `FlutterError.onError` + `PlatformDispatcher.onError` (`captureUncaughtErrors: false` opts out) → `uncaughtError` events (`source`, `fatal`, `context`, coalesced repeats; previous handlers still called), `Telemetry.error` for manual ones; `errorsOf`/`errors` list them, the viewer draws one "Uncaught errors" row above the tracks. `ChassisTelemetry` untouched. Fixture: #89/#90 spliced by hand to keep the pinned timings. Committed the same day: the flight recorder's retention (`--max-recordings`, `--max-size`, `DELETE /api/sessions[/:id]`, deletable from the home screen), the viewer's debug-mode rework (Overview / Debug modes, Record / Stop / Clear on a view restarted from what is alive, playback, timeline strip + lanes, ports folded into implementations, overlay scrollbars, Geist), and the doctrine rule "scope ids travel with the message" (coding rules + create-* skills).
