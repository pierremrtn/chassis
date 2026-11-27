# chassis viewer

The web UI of the chassis telemetry tooling: a live map of the app's architecture, a scrubbable timeline, and a typed event inspector over traces produced by `chassis_telemetry`. Served by `dart run chassis_devtools:viewer` (package `chassis_devtools`), which also relays live sessions from running apps.

![Chassis viewer architecture map](../docs/assets/viewer/overview.jpg)

![Chassis viewer state diff beside the session timeline](../docs/assets/viewer/state-diff.jpg)

For app setup and everyday use, start with [Telemetry & the viewer](../docs/07_telemetry.md).
For terminal debugging, see [Debugging with agents](../docs/08_agent_debugging.md).
This README covers development of the viewer itself.

Stack: Vite + React + TypeScript + zustand, `@xyflow/react` for the map. No backend of its own — it talks to the devtools server over REST and a WebSocket ([protocol reference](../chassis_devtools/README.md#protocol)).

## Develop

Prerequisites: the repository's Flutter SDK requirement (**Dart 3.13+**) and
**Node.js 22.12+**. Run `flutter pub get` at the repository root to resolve the
Dart workspace, and `npm ci` in `viewer/` to install the locked frontend dependencies.

```bash
# From the repository root, after the one-time dependency installation:
dart run tool/devtools.dart dev
```

Open [http://localhost:5173](http://localhost:5173). Vite proxies API and WebSocket
requests to the server on port 9137. React/CSS changes use Vite hot reload;
Dart changes in `chassis_devtools` or `chassis_trace` restart the server.
Ctrl+C stops both processes. Use `dev --port 9147` to choose another backend
port; the proxy follows it. Apps must then connect to that same port.
No `dart install` or native build is involved in daily development.

The processes also work independently: `dart run chassis_devtools:viewer
--no-open` at the root and `npm run dev` in `viewer/`.

**Open the sample trace** loads
`chassis_trace/test/fixtures/sample.chassis-trace.json`, copied into
`public/` by `npm run dev` / `npm run build`.

To feed the same trace through the live connection, use a third terminal at
the **repository root**:

```bash
dart run chassis_devtools:replay chassis_trace/test/fixtures/sample.chassis-trace.json --speed 0.1 --loop
```

Replay streams recorded events; it does not execute the original app.
Use `--no-persist` on the viewer server for a demo that should not save new
sessions, or `--traces-dir /tmp/chassis-viewer-traces` to isolate its recordings.

## Contract

- `src/trace/types.gen.ts` is **generated** from `chassis_trace/trace.schema.json` (`npm run gen:types`); CI fails when it is stale (`npm run check:types-fresh`).
- `npm run validate:fixture` validates the fixture trace against the schema (ajv).
- `npm test` runs the model tests (vitest): flows, tracks, graph merge with the static map, diff.

## Build and publish the package

```bash
# From the repository root:
dart run tool/devtools.dart package
dart run tool/devtools.dart verify
```

`package` builds the UI and prepares `chassis_trace` and `chassis_devtools`
under `build/devtools/`, with standalone hosted dependencies. The prepared
devtools package contains the UI as compressed Dart constants, including
fonts and the sample trace. `dart install` compiles everything into one
executable; consumers do not need Node, Flutter, or a checkout of this repo.
The generated Dart file exists only in the ignored staging directory.

`verify` installs a temporary copy using an isolated Dart install directory,
checks that dependency resolution contains no Flutter, hides the package
sources, and exercises the installed executable from an unrelated directory:
UI assets, session deep links, a live WebSocket, and the query subcommand.
It uses a temporary path dependency for the new `chassis_trace` package so
verification also works before its first publication. It does not change the
developer's installed commands or the prepared release manifests.

Publish `build/devtools/chassis_trace` first, then
`build/devtools/chassis_devtools`, using `dart pub publish` in each directory.
The source devtools manifest has `publish_to: none` to prevent an accidental
release without UI assets. After publication, users install with:

```bash
dart install chassis_devtools
chassis-devtools
```

For a quick local server build, `npm run build` in `viewer/` still writes to
`chassis_devtools/ui/`, served by `dart run chassis_devtools:viewer`.

## Standalone online demo

```bash
# From the repository root, using the committed example recording:
dart run tool/devtools.dart demo

# Or choose the trace to ship with the demo (JSON or NDJSON):
dart run tool/devtools.dart demo --trace /path/to/demo.chassis-trace.json
```

Upload the contents of `viewer/dist/demo/` to any static host. There is no
Dart server to deploy. The page preloads the trace, displays a **DEMO** badge,
and makes no API or WebSocket connections. Navigation uses URL fragments and
relative assets, so hosting under `/chassis/demo/` works without SPA rewrites.
People can still open their own local trace files entirely in the browser.
Refreshing a session link reloads the bundled trace.

The supplied trace is publicly downloadable as part of the demo. Use a
recording intended for public distribution. For architectural context beyond
observed flows, record the trace with `TelemetryRecorder(staticMap: chassisMap)`.

Preview with `npm run preview:demo` in `viewer/`, or develop this mode with
`npm run dev:demo`. CI builds a `chassis-devtools-demo` artifact ready to upload;
it does not publish the site automatically.

## Documentation screenshots

The public screenshots in [docs/assets/viewer](../docs/assets/viewer/) were
captured on **2026-09-17** from the built viewer using the bundled fixture,
opened as **RECORDED** demo data. They are real UI captures, not design mockups:

| File | How to reproduce the view |
|---|---|
| `overview.jpg` | Open the sample, choose **Overview**, and dismiss the missing-static-map hint. The fixture alone produces the observed ViewModel → message → handler graph. |
| `debug-errors.jpg` | Choose **Debug**, select **All**, go to the end, open **Errors**, and select the `GetDailySummaryQuery` failure in flow #13. Collapse the map and resize the event/timeline split to expose the tracks. |
| `state-diff.jpg` | In that layout, open **State** and select the `FoodSearchState` change at approximately 231 ms (`grap` → `grape`). |

Keep the sample-data caption when using these images. To refresh them, build
the current UI, follow these steps at the browser's default viewport, and
replace the corresponding JPEGs. Avoid using application recordings containing
private business data in public documentation.

## Layout

- `src/trace/` — parse (JSON document / NDJSON), value helpers, time formatting, generated types
- `src/model/` — the derived session model (flows by `dispatchId`, tracks by ViewModel, state histories), the map graph (runtime + static, provenance, layout), diffs, event descriptions
- `src/store/` — zustand store: server connection, sessions, the open session (file/live), selection, playhead, filters, band layout
- `src/components/` — `Shell` (top bar), `Home`, `SessionWorkspace` (map / timeline / events bands + inspector), `map/`, `timeline/` (canvas), `events/` (virtualized log), `inspector/` (value tree, causal chain, state diff)
