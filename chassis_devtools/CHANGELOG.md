# Changelog

## 0.1.0

- Initial release: `LiveSink` (WebSocket NDJSON stream to the viewer),
  `TraceFileSink` (incremental NDJSON file), and `dart run
  chassis_devtools:viewer` — serves the viewer UI, relays live sessions to
  the browser, persists and lists recorded traces.
- Session query routes on the viewer server, JSON or text (`Accept:
  text/plain`): `/api/sessions/:id/overview`, `/events` (filters,
  `afterSeq` cursor, `limit`, long-poll `follow`), `/dispatches/:id`,
  `/state`, `/errors`, and `/marks` (agent cursors stored in a
  `<trace>.marks.json` sidecar).
- `dart run chassis_devtools:query`: the terminal channel for humans and
  coding agents — `sessions`, `overview`, `events` (filters, cursor,
  `--follow`), `dispatch`, `state`, `errors`, `map`, `describe`, `export`,
  `mark`; text or `--format json`; against the running viewer or a trace
  file (`--file`).
- Uncaught errors: `/errors` and `query errors` list the `uncaughtError`
  events with their source, context, and stack head; the viewer draws them
  as a row above the timeline's tracks, lists them in the Errors tab, and
  inspects them like any event.
- Recordings: the store keeps the newest 30, under 200 MB, for 30 days
  (`--max-recordings`, `--max-size`; a session that ends without an event
  is not kept); `DELETE /api/sessions/:id` and `DELETE /api/sessions`
  remove recordings — never a live session — from the home screen too.
