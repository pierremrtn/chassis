// The Log's reading of the session — presentation only, on top of the
// model's `describeEvent`: which events make the story, and how each one
// is worded once its kind is already on the row.
import type { EventDescription } from '../../model/describe'
import { changedFields, diffValues } from '../../model/diff'
import { previousState, type SessionModel } from '../../model/session'
import { expandReprs } from '../../trace/repr'
import type { TraceEvent } from '../../trace/types.gen'

/** One row of the Log: the event and where it sits in time. */
export interface LogEntry {
  seq: number
  t: number
}

const fieldsCache = new WeakMap<TraceEvent, string[] | null>()

/**
 * The fields a `stateChanged` changed, diffed on the same expansion the
 * inspector shows (`toString()`-only states parsed back into fields — on
 * the raw text the whole value changes and no field is named). null when
 * there is no earlier state to compare with.
 */
export function changedFieldsOf(model: SessionModel, event: TraceEvent): string[] | null {
  if (event.kind !== 'stateChanged') return null
  const cached = fieldsCache.get(event)
  if (cached !== undefined) return cached
  const prev = previousState(model, event)
  const fields = prev ? changedFields(diffValues(expandReprs(prev.value), expandReprs(event.next))) : null
  fieldsCache.set(event, fields)
  return fields
}

/** `language` · `items, filter` · `a, b, c +2` — the fields, not a count. */
export function fieldsLabel(fields: string[]): string {
  if (fields.length === 0) return 'no change'
  const shown = fields.slice(0, 3).join(', ')
  return fields.length > 3 ? `${shown} +${fields.length - 3}` : shown
}

/** What happened, worded for a row whose kind is already visible. */
export function logDetail(model: SessionModel, event: TraceEvent, d: EventDescription): string {
  switch (event.kind) {
    case 'viewModelCreated':
      return event.stateType
    case 'viewModelDisposed':
      return ''
    case 'stateChanged': {
      const fields = changedFieldsOf(model, event)
      return fields === null ? 'first state' : fieldsLabel(fields)
    }
    case 'eventSent':
      return event.buffered ? 'buffered' : ''
    case 'watchEmission':
      return d.detail === 'emission' ? '' : d.detail
    case 'watchEnded':
      return event.reason
    case 'dispatchSent': {
      // The policy explains what the outcome rows around this dispatch did;
      // the default (concurrent) goes without saying.
      const policy = d.flow?.policy
      const named = policy && policy.type !== 'concurrent' ? `${policy.type}${policy.debounceMs ? ` ${policy.debounceMs} ms` : ''}` : ''
      return named ? `${d.detail} · ${named}` : d.detail
    }
    default:
      return d.detail
  }
}

/**
 * The next (or previous) entry from the selection — or, when nothing of the
 * log is selected, from the playhead: ↓ / ↑ in the log, the transport's
 * step buttons. `undefined` at either end.
 */
export function stepLog(log: LogEntry[], selectedSeq: number | null, playhead: number | null, dir: 1 | -1): LogEntry | undefined {
  if (log.length === 0) return undefined
  const i = selectedSeq === null ? -1 : log.findIndex((e) => e.seq === selectedSeq)
  if (i !== -1) return log[i + dir]
  const at = playhead ?? Infinity
  if (dir === 1) return log.find((e) => e.t >= at)
  for (let j = log.length - 1; j >= 0; j--) if (log[j]!.t < at) return log[j]
  return undefined
}

/**
 * Whether the Log shows the event. The Log tells the story; the mechanics
 * of a dispatch — the request, and an outcome that let it through — are
 * one row, the dispatch itself. A state that did not change is no event.
 * The Flow and State tabs keep every event.
 */
export function inLog(model: SessionModel, event: TraceEvent): boolean {
  switch (event.kind) {
    case 'dispatchRequested':
      return false
    case 'policyOutcome':
      return event.decision !== 'immediate'
    case 'stateChanged': {
      const fields = changedFieldsOf(model, event)
      return fields === null || fields.length > 0
    }
    default:
      return true
  }
}
