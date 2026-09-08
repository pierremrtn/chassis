// Decoding of the two wire forms (TRACE_FORMAT.md § Documents): the JSON
// document and NDJSON (header line, then one event per line).
import type { TraceDocument, TraceEvent, TraceSession } from './types.gen'

export const TRACE_FORMAT = 'chassis-trace'
export const TRACE_VERSION = 1

export class TraceFormatError extends Error {}

export interface ParsedTrace {
  session: TraceSession
  events: TraceEvent[]
}

function checkFormat(json: Record<string, unknown>): void {
  if (json.format !== TRACE_FORMAT) {
    throw new TraceFormatError(`Not a ${TRACE_FORMAT} document (format: ${String(json.format)})`)
  }
  const version = json.version
  if (typeof version !== 'number' || version > TRACE_VERSION) {
    throw new TraceFormatError(
      `Unsupported ${TRACE_FORMAT} version ${String(version)} (this viewer reads up to ${TRACE_VERSION})`,
    )
  }
}

function isRecord(x: unknown): x is Record<string, unknown> {
  return typeof x === 'object' && x !== null && !Array.isArray(x)
}

/** Parses a JSON document object already decoded. */
export function traceFromDocument(doc: unknown): ParsedTrace {
  if (!isRecord(doc)) throw new TraceFormatError('Trace must be a JSON object')
  checkFormat(doc)
  if (!isRecord(doc.session)) throw new TraceFormatError('Trace without a session header')
  const events = Array.isArray(doc.events) ? (doc.events as TraceEvent[]) : []
  return { session: doc.session as unknown as TraceSession, events }
}

/** Parses either wire form from text. */
export function parseTrace(text: string): ParsedTrace {
  const trimmed = text.trimStart()
  if (!trimmed) throw new TraceFormatError('Empty trace')
  const nl = trimmed.indexOf('\n')
  const firstLine = nl === -1 ? trimmed : trimmed.slice(0, nl)
  const looksLikeDocument =
    nl === -1 ||
    firstLine.trimEnd() === '{' ||
    !firstLine.trimEnd().endsWith('}') ||
    firstLine.includes('"events"')
  if (looksLikeDocument) {
    return traceFromDocument(JSON.parse(trimmed))
  }
  let session: TraceSession | undefined
  const events: TraceEvent[] = []
  for (const line of trimmed.split('\n')) {
    if (!line.trim()) continue
    const json = JSON.parse(line) as Record<string, unknown>
    if ('format' in json) {
      // The header — or a repeat of it, which a resumed stream carries:
      // the first one wins, the repeats are skipped.
      if (session) continue
      checkFormat(json)
      if (!isRecord(json.session)) throw new TraceFormatError('NDJSON header without a session')
      session = json.session as unknown as TraceSession
      continue
    }
    if (!session) throw new TraceFormatError('NDJSON trace without a header line')
    events.push(json as unknown as TraceEvent)
  }
  if (!session) throw new TraceFormatError('NDJSON trace without a header line')
  return { session, events }
}

/** Encodes a trace as a JSON document (what "Save trace" downloads). */
export function encodeTraceDocument(session: TraceSession, events: TraceEvent[]): string {
  const doc: TraceDocument = { format: TRACE_FORMAT, version: TRACE_VERSION, session, events }
  return JSON.stringify(doc)
}
