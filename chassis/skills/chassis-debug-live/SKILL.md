---
name: chassis-debug-live
description: Debug a running Chassis application, or a recorded `.chassis-trace.json`, through the telemetry channel — `dart run chassis_devtools:query` — instead of reading logs or guessing from the UI. Use when a bug is reported against a running app ("the state did not update", "toggling does nothing", "why did X happen"), when a trace file is handed over, or when a fix must be verified at runtime. Covers the mark / reproduce / follow / dispatch / state / describe workflow and how to read the output.
---
# Debugging a Live Chassis App

## Contents
- [Core Concepts](#core-concepts)
- [Prerequisites](#prerequisites)
- [Workflow](#workflow)
- [Reading the Output](#reading-the-output)
- [Rules](#rules)
- [Boundary](#boundary)
- [Examples](#examples)
- [Claude Code Note](#claude-code-note)

## Core Concepts

A Chassis app with telemetry enabled records every ViewModel, dispatch, policy decision, result, watch emission, state change, and one-time event as a **trace**: a session header plus a sequence of typed events. The viewer renders it for humans; `dart run chassis_devtools:query` renders it for a terminal, in compact text sized for a context window, or as JSON. Both read the same trace and give the same answers.

The vocabulary the output uses:

- **Session** — one run of the app, live (the app is connected to the viewer server) or recorded (a file under `~/.chassis/traces`, or one given with `--file`). `query sessions` lists them; the single connected app is the default.
- **`seq`** — the 1-based, dense number of an event, minted by the app. It is the cursor of the channel: every event line starts with it, `events --after-seq N` continues from it, `mark` records one before a manipulation.
- **`t`** — microseconds since the session started, shown as `+mm:ss.mmm`.
- **`dispatchId` / flow** — one run, read, or watch. A run/read flow is `dispatchRequested → policyOutcome → dispatchSent → resultReceived`; a watch flow is `watchStarted → watchEmission* → watchEnded`. `dispatch <id>` shows one flow as a chain.
- **Track** — one ViewModel instance, named `Type#n` (`TodoViewModel#1`): its flows, its state history, its events.
- **Policy outcome** — how the `RunPolicy` arbitrated a request: `immediate`, `queued` (sequential), `debounced` (restartable with a window), `dropped` (droppable while another run is in flight — `winner #k` names the run whose result it rides). A `resultReceived` with `invalidation superseded` or `disposed` arrived but was not reported to the callbacks.
- **`stateChanged`** carries only the next state; the previous one is the ViewModel's last state. `state <vm> --diff` computes the difference; `dispatch` attributes each state change to the flow whose event preceded it on the same ViewModel.
- **Payloads** — states, params, results are encoded best-effort: objects with `toJson()` show their fields, others show as `Type(toString)`. `Instance of 'TodoState'` means the state class has no `toJson()` — add one (hand-written is fine) before investigating state contents.

## Prerequisites

1. The app records telemetry and streams it in debug builds — the composition root wires `TelemetryRecorder` with `LiveSink.localhost()` (see `chassis-bootstrap-app`, "Telemetry in debug").
2. The viewer server is running **from the app's directory** (so it finds `chassis_map.json`): `dart run chassis_devtools:viewer`. It records every live session under `~/.chassis/traces`.
3. The static map is built (`chassis_builder:chassis_map` enabled in `build.yaml`, then `dart run build_runner build`): `describe` and `map` then resolve names to `file:line` and show edges the app never exercised.

Check with one command:

```bash
dart run chassis_devtools:query sessions
```

`* <id> live …` is the session the other commands use by default. Exit code 2 means no server (start the viewer); an empty list means the app is not connected (run it in debug, check the sink); several `live` rows need `--session <id>`.

With a trace file and no app, every command but `sessions`, `mark`, and `--follow` works the same way:

```bash
dart run chassis_devtools:query --file bug.chassis-trace.json overview
```

## Workflow

- [ ] **Step 1 — Take the bearings.** `query overview`: which ViewModels are alive, which messages were dispatched and how they went (errors, dropped, debounced, superseded, median durations), how many errors. Then `query errors` — an existing error often is the bug.
- [ ] **Step 2 — Mark, reproduce, follow.** `query mark start` prints the cursor (`mark #212 …`). Reproduce the bug — drive the simulator yourself when you can, otherwise ask the human to do it now — while `query events --after-seq 212 --follow` waits; it returns once the app has been idle for 3 s (or at 60 s). Then `query mark end` so the window is on record.
- [ ] **Step 3 — Find the suspicious flow.** In the followed events, look for what is missing or wrong: a `dispatchRequested` without a `dispatchSent` (policy), a `policyOutcome dropped` / `debounced` where an `immediate` was expected, a `resultReceived` carrying `AsyncError` or `invalidation superseded`, a `watchEmission` not followed by a `stateChanged`, or no dispatch at all (the widget never called the ViewModel). `query errors --after-seq 212` isolates the failures of the window.
- [ ] **Step 4 — Read the chain.** `query dispatch <id>`: steps with the time between them, params, the result, and the state changes and events the flow caused. This tells whether the handler ran, what it returned, and what the ViewModel did with it.
- [ ] **Step 5 — Read the state.** `query state <ViewModel> --at-seq <seq of the resultReceived> --diff`: the state in force right after the flow, and what changed since the previous state. A result that arrived with no matching field change points at the callback (`onSuccess` / `onState`) or at the `copyWith`.
- [ ] **Step 6 — Locate the source.** `query describe <Handler or Message>`: `source lib/…:line`, the edges around it with their provenance, the registry entry. Open that file now, not before.
- [ ] **Step 7 — Write the failing test first**, from the observed sequence: a handler test (`chassis-write-handler-test`) when the chain shows the handler returned the wrong result or threw; a ViewModel test through `TestMediator` (`chassis-test-view-model`) when the handler was right and the state or the policy is wrong. Reproduce the exact params and outcome the trace shows.
- [ ] **Step 8 — Fix, hot reload, verify at runtime.** After the fix and a hot reload (the Flutter tooling, not this skill): `query mark verify`, reproduce again, `query events --after-seq <verify seq> --follow`, `query errors --after-seq <verify seq>`, and `query state … --diff` on the new flow. The bug is fixed when the runtime shows it, not when the test passes alone.

## Reading the Output

**Event lines** — `#seq`, clock, kind, subject · detail, owner, flow:

```
#12     +00:00.007   dispatchRequested  LogMealCommand · droppable                        JournalViewModel#1  flow #3
#13     +00:00.007   policyOutcome      LogMealCommand · immediate                        JournalViewModel#1  flow #3
#14     +00:00.007   dispatchSent       LogMealCommand · → LogMealHandler                 JournalViewModel#1  flow #3
#15     +00:00.007   dispatchRequested  LogMealCommand · droppable                        JournalViewModel#1  flow #4
#16     +00:00.007   policyOutcome      LogMealCommand · dropped · winner #3              JournalViewModel#1  flow #4
#17     +00:00.051   resultReceived     LogMealCommand · AsyncData<Meal>                  JournalViewModel#1  flow #3
#18     +00:00.051   stateChanged       JournalState · 1 field changed                    JournalViewModel#1
```

Flow #4 was **dropped**: the policy is `droppable` and #3 was in flight, so the second tap took #3's result. Nothing is broken here — a second tap that "does nothing" with a `droppable` policy is the policy working. Whether it should be `droppable` is a design question for the ViewModel, not a handler bug.

**A chain** (`query dispatch 8`):

```
flow #8 · read · SearchFoodQuery · FoodSearchViewModel#3 · → SearchFoodHandler · done · policy restartable 30 ms
params
  text: 'gre'
chain
  #33   +00:00.100            dispatchRequested #8 · FoodSearchViewModel · SearchFoodQuery
  #34   +00:00.100 +3 µs      policyOutcome debounced · joined the 30 ms window
  #36   +00:00.133 +33 ms     dispatchSent → SearchFoodHandler · SearchFoodQuery
  #37   +00:00.162 +29 ms     resultReceived AsyncData<List<Food>> · invalidation none
  total 62 ms · handler 29 ms · wait 33 ms
result
  AsyncData<List<Food>> · 1 item
    value: List (1)
      0: Food
        name: 'Greek yogurt'
        kcalPer100g: 59
effects
  #35     +00:00.133   stateChanged       FoodSearchState · 2 fields changed                FoodSearchViewModel#3
  #38     +00:00.162   stateChanged       FoodSearchState · 1 field changed                 FoodSearchViewModel#3
```

`wait 33 ms` is the debounce window; `handler 29 ms` is the repository call; the two effects are the loading state (before the dispatch) and the data state (after the result). Flows #6 and #7 of the same window have only `dispatchRequested` and `policyOutcome debounced` — they never dispatched, which is what a debounce does.

**An error** (`query errors`):

```
#70     +00:00.345   resultReceived     GetDailySummaryQuery · AsyncError · TimeoutFail…  JournalViewModel#1  flow #13
  TimeoutFailure · TimeoutException: summary service did not answer
  dispatchRequested → immediate → dispatchSent → AsyncError<DailySummary> · total 33 ms
  #0      InMemoryJournalRepository.summary (file:///…/journal_repository.dart:115:22)
```

The error type, its message, the shape of the chain, and the top of the stack trace: enough to know the handler ran and the repository threw. `query dispatch 13` shows the params and the state the ViewModel set afterwards (`AsyncError` with the previous data kept, or not).

**A state diff** (`query state JournalViewModel --at-seq 18 --diff`):

```
JournalViewModel#1 · alive
state #18 +00:00.051 · JournalState · previous #9
JournalState
  entries: AsyncData<List<Meal>> · 0 items
    value: List (0)
  summary: AsyncLoading<DailySummary>
    previous: null
  lastLoggedId: '8f21-b0'
diff vs #9
~ lastLoggedId: null → '8f21-b0'
```

One field changed. If the bug report says "the list did not update", note that `entries` is untouched by this flow — the list comes from the watch (`WatchDailyJournalQuery`, flow #1), whose next emission (#20) and state change (#21) are the events to read.

**A node** (`query describe ToggleTodoHandler`):

```
ToggleTodoHandler · handler
source lib/application/todo_handlers.dart:38
presence static · observed
runtime 2 dispatches · median 1.1 ms
edges
  → TodoRepository · dependsOn · inferred
  ← ToggleTodoCommand · handledBy · confirmed
```

`source` is where to open the file. Provenance: `inferred` = in the code, never observed; `confirmed` = in the code and observed; `runtime-only` = observed but absent from the static map — the static analysis missed a dispatch (report it).

## Rules

- **DO** locate the problem by `seq` window before opening any source file — `mark`, reproduce, `events --after-seq --follow`, `errors --after-seq`. *The trace says which flow misbehaved; the code says why. Reading code first means guessing which code.*
- **DO** read the chain (`dispatch`) and the state diff (`state --diff`) before deciding whether the bug is in the handler, the ViewModel callback, the policy, or the widget. *Each has its own signature: a wrong result is the handler; a right result with a wrong state is the callback; a request without a dispatch is the policy; no request at all is the widget.*
- **DO** treat a `dropped` or `debounced` outcome as a `RunPolicy` question, not a handler bug. *The policy did what it was asked. Check the policy the ViewModel passes to `run`/`read` against the interaction it serves (`chassis-create-view-model`, `chassis-optimistic-update`).*
- **DO** treat `invalidation superseded` as expected for a `restartable` read whose newer request won. *The older result was discarded by design; the newer flow carries the state.*
- **DO** write the failing test from the observed sequence — the exact params, the exact result or error, the exact state before and after — before fixing. *The trace is the reproduction; the test keeps it.*
- **DO** verify the fix at runtime with a new mark and the same commands. *A test proves the logic; the followed events prove the app.*
- **DO** report a `runtime-only` edge shown by `map` or `describe`. *The static map missed a dispatch the app made — a blind spot of the analysis worth a note, not a bug in the app.*
- **DON'T** patch from the UI symptom alone. *"The checkbox did not toggle" has at least four causes with four different fixes; the trace tells them apart in three commands.*
- **DON'T** add `print` or `debugPrint` calls to investigate. *Every dispatch, result, and state change is already recorded. If an infrastructure signal is missing (a token expired, connectivity dropped), record it with `Telemetry.log('name', data: {...})` at the place the signal originates — and only then.*
- **DON'T** commit changes to `chassis_map.json` you did not produce with `dart run build_runner build`. *The map is generated and deterministic; hand edits drift.*
- **DON'T** dump raw events without a filter or a cursor into your context. *`events` caps at 200 lines and tells how to continue; use `--kind`, `--vm`, `--dispatch`, `--since`, or `--format json` piped to a file when a full dump is needed.*

## Boundary

This skill covers the telemetry channel only. Building, hot reload, `pub`, the widget tree, Dart analysis errors, and runtime exceptions outside a dispatch belong to the Dart and Flutter tooling (the Dart MCP server, `flutter run`, `dart analyze`). Driving the UI to reproduce belongs to the simulator tooling. Writing the tests belongs to `chassis-write-handler-test` and `chassis-test-view-model`; wiring telemetry belongs to `chassis-bootstrap-app`.

The channel is read-only: nothing can be dispatched into the app from here. To exercise a handler with chosen inputs, write a handler test; to exercise the whole app, drive its UI.

## Examples

### A live session: "toggling a todo sometimes does nothing"

```
$ dart run chassis_devtools:query sessions
* 3f9c2a41-…                          live      2026-09-08T14:02:11    212 events   1.4 min  todo · debug · iPhone 17 Pro
* = default session

$ dart run chassis_devtools:query mark start
mark #212 +01:04.318 start

(reproduce: tap the checkbox of "Buy milk" twice, fast)

$ dart run chassis_devtools:query events --after-seq 212 --follow
#213    +01:06.002   dispatchRequested  ToggleTodoCommand · droppable                     TodoViewModel#1  flow #9
#214    +01:06.002   policyOutcome      ToggleTodoCommand · immediate                     TodoViewModel#1  flow #9
#215    +01:06.003   dispatchSent       ToggleTodoCommand · → ToggleTodoHandler           TodoViewModel#1  flow #9
#216    +01:06.131   dispatchRequested  ToggleTodoCommand · droppable                     TodoViewModel#1  flow #10
#217    +01:06.131   policyOutcome      ToggleTodoCommand · dropped · winner #9           TodoViewModel#1  flow #10
#218    +01:06.204   resultReceived     ToggleTodoCommand · AsyncData<void>               TodoViewModel#1  flow #9
#219    +01:06.205   watchEmission      WatchTodosQuery · 1 item                          TodoViewModel#1  flow #1
#220    +01:06.205   stateChanged       TodoState · 1 field changed                       TodoViewModel#1

$ dart run chassis_devtools:query dispatch 10
flow #10 · command · ToggleTodoCommand · TodoViewModel#1 · → ToggleTodoHandler · dropped · policy droppable
params
  id: '0'
chain
  #216  +01:06.131            dispatchRequested #10 · TodoViewModel · ToggleTodoCommand
  #217  +01:06.131 +21 µs     policyOutcome dropped · run #9 in flight — takes its result
  total 21 µs
```

The second toggle was dropped by a `droppable` policy while the first was still in flight (200 ms in the repository). The handler never saw it. The fix is in the ViewModel's `toggleTodo` — a toggle is not idempotent, so `droppable` is the wrong policy; `sequential` runs both in order — and the test to write first is a ViewModel test through `TestMediator` that dispatches two toggles back to back and expects two runs (`chassis-test-view-model`, "Testing `RunPolicy` Behavior").

After the fix and a hot reload:

```
$ dart run chassis_devtools:query mark verify
mark #240 +02:10.877 verify

(reproduce: two fast taps)

$ dart run chassis_devtools:query events --after-seq 240 --follow --kind policyOutcome,resultReceived
#242    +02:12.410   policyOutcome      ToggleTodoCommand · immediate                     TodoViewModel#1  flow #12
#245    +02:12.531   policyOutcome      ToggleTodoCommand · queued                        TodoViewModel#1  flow #13
#246    +02:12.612   resultReceived     ToggleTodoCommand · AsyncData<void>               TodoViewModel#1  flow #12
#250    +02:12.815   resultReceived     ToggleTodoCommand · AsyncData<void>               TodoViewModel#1  flow #13

$ dart run chassis_devtools:query errors --after-seq 240
(no errors)
```

### A trace file: "the summary shows an error after logging a meal"

```
$ dart run chassis_devtools:query --file evolveme.chassis-trace.json errors
#70     +00:00.345   resultReceived     GetDailySummaryQuery · AsyncError · TimeoutFail…  JournalViewModel#1  flow #13
  TimeoutFailure · TimeoutException: summary service did not answer
  dispatchRequested → immediate → dispatchSent → AsyncError<DailySummary> · total 33 ms
  #0      InMemoryJournalRepository.summary (file:///…/journal_repository.dart:115:22)
#82     +00:00.400   resultReceived     DeleteMealCommand · AsyncError · StateError · B…  JournalViewModel#1  flow #15
  StateError · Bad state: journal entry 8f21-b0 was already removed
  dispatchRequested → queued → dispatchSent → AsyncError<void> · total 47 ms

$ dart run chassis_devtools:query --file evolveme.chassis-trace.json state JournalViewModel --at-seq 71 --diff
JournalViewModel#1 · disposed
state #71 +00:00.346 · JournalState · previous #68
JournalState
  entries: AsyncData<List<Meal>> · 1 item
  summary: AsyncError<DailySummary> · TimeoutFailure
    error: TimeoutFailure(TimeoutException: summary service did not answer)
    stackTrace: '#0      InMemoryJournalRepository.summary (file:///…'
    previous: AsyncData<DailySummary>
      value: DailySummary
        totalKcal: 142
        goal: 2100
  lastLoggedId: '8f21-b0'
diff vs #68
~ summary: AsyncLoading<DailySummary> → AsyncError<DailySummary> · TimeoutFailure
```

The summary read timed out; the ViewModel kept the previous summary inside the `AsyncError` (`previous`), so the UI can show the stale value with an error badge — the question for the code is whether the widget renders `AsyncError(previous: ...)` that way (`chassis-render-async-state`). The second error is a double delete queued by a `sequential` policy: the second run found the entry gone. Both chains name their handler; `describe DeleteMealHandler` gives the file to open.

## Claude Code Note

Allow the CLI without a prompt per call, in the app's `.claude/settings.json`:

```json
{
  "permissions": {
    "allow": ["Bash(dart run chassis_devtools:query:*)"]
  }
}
```

The viewer server must be started by a human or a long-running process (`dart run chassis_devtools:viewer` blocks); the CLI never starts it.
