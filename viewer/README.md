# chassis viewer

The web UI of the chassis telemetry tooling: a live map of the app's architecture, a scrubbable timeline, and a typed event inspector over traces produced by `chassis_telemetry`. Served by `dart run chassis_devtools:viewer` (package `chassis_devtools`), which also relays live sessions from running apps.

Stack: Vite + React + TypeScript + zustand, `@xyflow/react` for the map. No backend of its own — it talks to the devtools server over REST and a WebSocket (`chassis_devtools/README.md` § Protocol).

## Develop

```bash
# terminal 1 — the API/WebSocket server (from the chassis repo root or an app dir)
dart run chassis_devtools:viewer --no-open
# terminal 2 — the UI with hot reload, proxied to the server on 9137
cd viewer && npm install && npm run dev
```

Open http://localhost:5173. "Open the sample trace" on the home screen loads `chassis_telemetry/test/fixtures/sample.chassis-trace.json` (copied into `public/` by `npm run dev`/`build`). To replay it as a live app: `dart run chassis_devtools:replay ../chassis_telemetry/test/fixtures/sample.chassis-trace.json --speed 0.1 --loop`.

## Contract

- `src/trace/types.gen.ts` is **generated** from `chassis_telemetry/trace.schema.json` (`npm run gen:types`); CI fails when it is stale (`npm run check:types-fresh`).
- `npm run validate:fixture` validates the fixture trace against the schema (ajv).
- `npm test` runs the model tests (vitest): flows, tracks, graph merge with the static map, diff.

## Build

`npm run build` type-checks and writes the production bundle to `../chassis_devtools/ui/`, which `dart run chassis_devtools:viewer` serves and `dart pub publish` ships. The directory is git-ignored; CI builds it.

## Layout

- `src/trace/` — parse (JSON document / NDJSON), value helpers, time formatting, generated types
- `src/model/` — the derived session model (flows by `dispatchId`, tracks by ViewModel, state histories), the map graph (runtime + static, provenance, layout), diffs, event descriptions
- `src/store/` — zustand store: server connection, sessions, the open session (file/live), selection, playhead, filters, band layout
- `src/components/` — `Shell` (rail + top bar), `Home`, `SessionWorkspace` (map / timeline / events bands + inspector), `map/`, `timeline/` (canvas), `events/` (virtualized log), `inspector/` (value tree, causal chain, state diff)
