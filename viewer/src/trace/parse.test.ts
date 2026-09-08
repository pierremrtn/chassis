import { describe, expect, it } from 'vitest'

import { parseTrace, TraceFormatError } from './parse'

const header = JSON.stringify({
  format: 'chassis-trace',
  version: 1,
  session: { id: 's1', startedAt: '2026-08-23T12:00:00.000Z', app: 'evolveme' },
})
const event = (seq: number) => JSON.stringify({ seq, t: seq * 1000, kind: 'custom', name: `e${seq}`, data: {} })

describe('parseTrace (NDJSON)', () => {
  it('reads a header line then one event per line', () => {
    const parsed = parseTrace([header, event(1), event(2), ''].join('\n'))
    expect(parsed.session.id).toBe('s1')
    expect(parsed.events.map((e) => e.seq)).toEqual([1, 2])
  })

  it('skips a repeated header line (a resumed stream)', () => {
    const parsed = parseTrace([header, event(1), header, event(2)].join('\n'))
    expect(parsed.session.id).toBe('s1')
    expect(parsed.events.map((e) => e.seq)).toEqual([1, 2])
  })

  it('rejects event lines without a header', () => {
    expect(() => parseTrace([event(1), event(2)].join('\n'))).toThrow(TraceFormatError)
  })
})
