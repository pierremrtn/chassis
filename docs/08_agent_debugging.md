# Debugging with agents

The Chassis query CLI lets a coding agent inspect a running app or a saved trace: what was requested, which policy applied, whether the handler ran, what it returned, and how the ViewModel's state changed. Use the trace to identify the failing behavior, then use the source and a regression test to fix it.

The CLI observes the app. UI interactions, hot reload, tests, and code changes still use your usual Flutter and agent tools.

## Prepare the project

1. [Wire telemetry and start the viewer server](07_telemetry.md#set-up-the-app). Run it from the app root so it discovers `chassis_map.json`. The browser can remain closed with `dart run chassis_devtools:viewer --no-open`.
2. [Generate the static map](07_telemetry.md#add-the-static-architecture-map) so `describe` can return source locations.
3. [Enable the linter](09_linting.md) to catch structural mistakes while the agent edits code.
4. Install the bundled skills into the directory your agent uses:

```bash
# Default: .claude/skills/
dart run chassis:install_skills

# Or pass your agent's skills directory.
dart run chassis:install_skills .agents/skills
```

The `chassis-debug-live` skill teaches the runtime workflow. `chassis-test-view-model` and `chassis-write-handler-test` cover regression tests. Re-run the installer after upgrading Chassis so skills match the resolved package version.

A useful task description is:

> Use chassis-debug-live to investigate this behavior: toggling a todo twice quickly sometimes leaves the wrong state. Inspect the trace, identify the responsible dispatch and policy, add a regression test, fix the cause, and verify the same interaction again.

Include the expected behavior, reproduction steps, and device/session when more than one app is running.

## Select the right session

Run commands from a project where `chassis_devtools` is resolved:

```bash
dart run chassis_devtools:query sessions
dart run chassis_devtools:query overview
```

The CLI uses the single connected live session, or the most recent session if none is live. With multiple connected apps it asks you to select one. Pin the ID from `sessions` for every command in that investigation:

```bash
dart run chassis_devtools:query --session SESSION_ID overview
```

Global options go before the command. If the viewer uses another address or port:

```bash
dart run chassis_devtools:query --server http://127.0.0.1:9147 sessions
```

You can also set `CHASSIS_VIEWER_URL` in the agent's environment. The viewer uses HTTP for queries and WebSocket for the app's `LiveSink`; they share the server's port.

## Mark, reproduce, inspect, verify

### 1. Place a cursor before reproducing

```bash
dart run chassis_devtools:query mark before-toggle
```

The response includes the current event sequence, for example `mark #32 ... before-toggle`. A mark is a cursor stored beside the server recording; it does not dispatch anything to the app or add an event to its trace.

### 2. Reproduce and read only the new events

Perform the failing interaction in the app, then use the sequence returned by the mark:

```bash
# Replace 32 with the actual seq from the mark.
dart run chassis_devtools:query events --after-seq 32 --follow --idle 3s --timeout 30s
```

`--follow` returns when new events have arrived and the app becomes idle, when the timeout expires, or when it disconnects. It is a bounded wait, not a permanent stream. The cursor also includes events that arrived between the mark and this command.

Every event has a `seq`; related events share a `dispatchId`. These are different identifiers: use `seq` for `--after-seq` / `--at-seq`, and the flow's ID for `dispatch`.

### 3. Inspect the suspicious flow and its effects

The IDs below illustrate one investigation; use the IDs and ViewModel names from your own output:

```bash
dart run chassis_devtools:query dispatch 8
dart run chassis_devtools:query state TodoViewModel --at-seq 40 --diff
dart run chassis_devtools:query errors --after-seq 32
dart run chassis_devtools:query describe ToggleTodoHandler
```

| Evidence | What to investigate |
|---|---|
| `dispatchRequested` → `policyOutcome dropped`, with a winner flow | Another operation was in flight; inspect the `RunPolicy` and the winning flow |
| `queued` followed later by `dispatchSent` | The request waited for an earlier operation; inspect their durations |
| A result with `invalidation: superseded` or `disposed` | The handler completed, but its result was no longer applicable to this ViewModel |
| An `AsyncError` result or watch emission | Read the error, stack, causal chain, and error-state handling |
| An `uncaughtError` | Inspect its source and context; it may be outside any Chassis dispatch |
| A successful result with unexpected state | Inspect `state --diff`, callbacks, and subsequent watch emissions |

`describe` uses the map to return the node's source `file:line`, relationships, and registry entry when available. Regenerate the map after wiring changes; a map from another revision can point at stale locations. If several instances of a ViewModel exist, select one explicitly, for example `state 'TodoViewModel#1'`.

### 4. Turn the finding into a verified fix

Reproduce the behavior in the smallest appropriate regression test: a handler test for business logic or a ViewModel test through `TestMediator` for dispatch policies and state transitions. Check that it fails before changing the code. After the fix, run that test and the analyzer, regenerate wiring if needed, then hot reload or restart the app and repeat the interaction after a fresh mark.

A clean `errors` response alone does not prove the bug is fixed: a dropped command can be error-free. Confirm the expected dispatch count, policy outcomes, and final state too. Report the session/trace and relevant sequence or flow IDs alongside the test result.

## Try the workflow on a recording

No device or server is needed for these commands. From the Chassis repository root, inspect the bundled fixture:

```bash
dart run chassis_devtools:query --file chassis_trace/test/fixtures/sample.chassis-trace.json overview
dart run chassis_devtools:query --file chassis_trace/test/fixtures/sample.chassis-trace.json dispatch 4
```

The second command reports:

```text
flow #4 · command · LogMealCommand · JournalViewModel#1 · → LogMealHandler · dropped · policy droppable
params
  name: 'Greek yogurt, 200 g'
  kcal: 142
chain
  #15   +00:00.007            dispatchRequested #4 · JournalViewModel · LogMealCommand
  #16   +00:00.007 +104 µs    policyOutcome dropped · run #3 in flight — takes its result
  total 104 µs
```

The requested command has no `dispatchSent`: flow #3 was already running. That is evidence about the policy decision, before opening a source file. Whether dropping this action is correct depends on the app's intended behavior.

An exported bug trace uses the same workflow:

```bash
dart run chassis_devtools:query --file bug.chassis-trace.json overview
dart run chassis_devtools:query --file bug.chassis-trace.json errors
dart run chassis_devtools:query --file bug.chassis-trace.json --map chassis_map.json describe TodoViewModel
```

File mode supports the inspection and export commands; `sessions`, `mark`, and `--follow` require a server. `map` and `describe` can also work from a static map alone.

## Command reference

| Command | Purpose and useful options |
|---|---|
| `sessions` | List live and recorded sessions |
| `overview` | ViewModels, message counts, timings, policy outcomes, errors, open flows |
| `events` | Filter with `--after-seq`, `--kind`, `--vm`, `--dispatch`, `--since`, `--from`, `--to`, `--limit`; wait with `--follow` |
| `dispatch ID` | Flow steps, timings, parameters, result, and recorded effects |
| `state VM` | Current state, or `--at-seq N` / `--at T`; add `--diff` for changes from the previous snapshot |
| `errors` | Failed results/emissions and uncaught errors; optionally `--after-seq N` |
| `map` | Architecture nodes; filter with `--kind vm\|message\|handler\|port\|impl` and `--grep TEXT` |
| `describe NAME` | One node's source location and relationships |
| `export --out PATH` | Save a trace; optionally restrict with `--after-seq`, `--from`, or `--to` |
| `mark LABEL` | Place a cursor on a live session |

Run `dart run chassis_devtools:query COMMAND --help` for exact options. Session-time options (`--from`, `--to`, `--at`) accept `250ms`, `12.5s`, or `00:04.430`; a bare integer is microseconds since the session started. Duration options (`--since`, `--idle`, `--timeout`) accept values such as `30s`, `250ms`, or `2min`; bare numbers there mean seconds.

Text output is compact by default. For scripts and agents that need structured results:

```bash
dart run chassis_devtools:query --format json events --after-seq 32 --limit 100
dart run chassis_devtools:query export --out bug.chassis-trace.json
```

`events` defaults to **200 events per response**. In JSON, check `hasMore` and continue with `--after-seq` set to `nextAfterSeq` until the relevant interval is exhausted. Keep the same `--session` and filters across pages. A short page is not evidence that an expected event never happened if you have not read the rest.

## Troubleshooting

| Symptom | Next check |
|---|---|
| Exit **1**: usage error | Run `COMMAND --help`; check global-option placement and numeric IDs |
| Exit **2**: no server | Start `viewer --no-open`; check `--server` or `CHASSIS_VIEWER_URL` |
| Exit **3**: unknown or ambiguous session | Run `sessions`, select a current ID, and check the [device connection](07_telemetry.md#connect-a-device) |
| Exit **4**: unreadable trace | Check the path and format; use a JSON or NDJSON Chassis trace |
| No events after a mark | Check the connected app, debug telemetry setup, filters, and whether the action actually caused a dispatch |
| The map is empty in **Active** mode | The playhead may be before creation or after disposal; select **All** or move it |
| A payload only shows `Instance of ...` | Add `toJson()` to the state/result type and `params` to the message |
| `describe` has no source location | Generate and serve the matching `chassis_map.json` |
| The viewer UI is missing in a source checkout | Run `npm ci` and `npm run build` in `viewer/` |

Exit **0** means the query succeeded, including when `errors` returns failures from the app. Inspect its output; the CLI exit status is not an application-health test.

For raw REST routes and WebSocket messages, see the [devtools protocol reference](https://github.com/pierremrtn/chassis/tree/main/chassis_devtools#protocol).
