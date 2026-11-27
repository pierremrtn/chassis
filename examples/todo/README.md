# Chassis todo example

A runnable Flutter app demonstrating the [Chassis quick start](https://pierremrtn.github.io/chassis/00_quick_start/): add and toggle todos through command handlers, observe the list with a watch query, and render immutable ViewModel state.

It also demonstrates the complete debugging setup:

- `TelemetryRecorder`, `MemorySink`, and a debug-only `LiveSink` in [lib/main.dart](lib/main.dart).
- Message `params` and state/domain `toJson()` methods for readable trace payloads.
- The opt-in static architecture map in [build.yaml](build.yaml).
- The native `chassis_lint` plugin in [analysis_options.yaml](analysis_options.yaml).

## Run the app and viewer

Use a Flutter SDK with Dart **3.13+**. This example resolves Chassis packages through local paths and must stay inside the repository. It is a standalone package, so fetch its dependencies separately from the root workspace.

From the Chassis repository root:

```bash
# Build the viewer UI once for this source checkout.
cd viewer
npm ci
npm run build

# Resolve and generate the example.
cd ../examples/todo
flutter pub get
dart run build_runner build
flutter run
```

In another terminal, from `examples/todo`, start the viewer:

```bash
dart run chassis_devtools:viewer
```

Open the **todo** live session at [http://127.0.0.1:9137](http://127.0.0.1:9137), then add and toggle an item in the app. The map, event log, and timeline show the dispatch, handler result, watch emission, and state change. The app sends its generated `chassisMap` in the telemetry initialization header; the viewer keeps it with the session, including saved traces, regardless of its working directory.

`LiveSink.localhost()` works on desktop and the iOS simulator. For an Android emulator or physical device, follow the [connection guide](../../docs/07_telemetry.md#connect-a-device).

## Inspect from the terminal

With the app and viewer running, from this directory:

```bash
dart run chassis_devtools:query overview
dart run chassis_devtools:query mark before-toggle
# Toggle a todo, then substitute the mark's seq below.
dart run chassis_devtools:query events --after-seq 32 --follow --timeout 30s
dart run chassis_devtools:query state TodoViewModel --diff
dart run chassis_devtools:query describe ToggleTodoHandler
dart run chassis_devtools:query errors
```

Use the IDs returned by your session. The [agent debugging guide](../../docs/08_agent_debugging.md) covers causal chains, cursor pagination, recorded traces, and regression tests.

## Check changes

```bash
flutter analyze
flutter test
```

Regenerate with `dart run build_runner build` after changing handler wiring. The analyzer loads the linter through the local path configured in this example.
