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
