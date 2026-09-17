// Structure for values the encoder could only `toString()`.
//
// A Dart object without `toJson()` reaches the trace as
// `{"$type": "AppLocaleState", "$repr": "AppLocaleState(language: AsyncData<Language>(Language.en))"}`.
// The conventional Dart rendering — `Name(field: value, other: [1, 2])`
// (freezed, records, hand-written toString) — is regular enough to read
// back: `parseRepr` turns it into a `$type` object with fields, lists and
// maps into lists and maps, and leaves anything else as a string.
// Best-effort and presentation-only: the query layer keeps the raw text.
import type { Value, ValueObject } from './types.gen'
import { isValueObject } from './value'

const MAX_LENGTH = 20_000
const MAX_DEPTH = 32
const HEAD = /^[A-Za-z_$][\w$]*(?:<[^()]*?>)?(?=\()/
const KEY = /^([A-Za-z_$][\w$]*): /
const NUMBER = /^-?(?:\d+\.?\d*(?:[eE][+-]?\d+)?|Infinity|NaN)$/

/** The structured value behind a `toString()`, or undefined when it has no structure worth showing. */
export function parseRepr(text: string): Value | undefined {
  if (text.length === 0 || text.length > MAX_LENGTH) return undefined
  const p = new Parser(text)
  let value: Value
  try {
    value = p.value(0)
  } catch {
    return undefined
  }
  if (p.i !== text.length) return undefined
  return structured(value) ? value : undefined
}

function structured(v: Value): boolean {
  if (Array.isArray(v)) return v.length > 0
  if (isValueObject(v)) return Object.keys(v).some((k) => k !== '$type')
  return false
}

class Parser {
  i = 0
  private readonly s: string
  constructor(s: string) {
    this.s = s
  }

  value(depth: number): Value {
    if (depth > MAX_DEPTH) throw new Error('too deep')
    const rest = this.s.slice(this.i)
    const head = HEAD.exec(rest)
    if (head) {
      this.i += head[0].length + 1 // past '('
      return this.object(head[0], depth)
    }
    const c = this.s[this.i]
    if (c === '[') {
      this.i++
      return this.list(']', depth)
    }
    if (c === '{') {
      this.i++
      return this.mapOrSet(depth)
    }
    if (c === "'" || c === '"') return this.quoted(c)
    return atom(this.atomText())
  }

  /** `Name(` already consumed: `key: value, …` pairs, or positional values. */
  private object(type: string, depth: number): Value {
    const out: ValueObject = { $type: type }
    const positional: Value[] = []
    this.skipSpaces()
    while (this.s[this.i] !== ')') {
      if (this.i >= this.s.length) throw new Error('unterminated')
      const key = KEY.exec(this.s.slice(this.i))
      if (key) {
        this.i += key[0].length
        out[key[1]!] = this.value(depth + 1)
      } else {
        positional.push(this.value(depth + 1))
      }
      this.separator(')')
    }
    this.i++ // ')'
    if (positional.length === 1) {
      // The Async shapes name their single field; other types keep `$value`.
      const field = type.startsWith('AsyncData<') ? 'value' : type.startsWith('AsyncError<') ? 'error' : '$value'
      out[field] = positional[0]!
    } else if (positional.length > 1) {
      out.$value = positional
    }
    return out
  }

  private list(close: string, depth: number): Value[] {
    const out: Value[] = []
    this.skipSpaces()
    while (this.s[this.i] !== close) {
      if (this.i >= this.s.length) throw new Error('unterminated')
      out.push(this.value(depth + 1))
      this.separator(close)
    }
    this.i++
    return out
  }

  /** `{k: v, …}` is a Map; `{a, b}` a Set (shown as a list). */
  private mapOrSet(depth: number): Value {
    const entries: [string, Value][] = []
    const items: Value[] = []
    this.skipSpaces()
    while (this.s[this.i] !== '}') {
      if (this.i >= this.s.length) throw new Error('unterminated')
      const key = KEY.exec(this.s.slice(this.i))
      if (key) {
        this.i += key[0].length
        entries.push([key[1]!, this.value(depth + 1)])
      } else {
        // A non-identifier key (`'a b': 1`, `12: x`): text up to `: `.
        const start = this.i
        const text = this.atomText(true)
        if (this.s.startsWith(': ', this.i)) {
          this.i += 2
          entries.push([unquote(text), this.value(depth + 1)])
        } else {
          this.i = start
          items.push(this.value(depth + 1))
        }
      }
      this.separator('}')
    }
    this.i++
    if (entries.length === 0) return items
    const map: ValueObject = { $type: 'Map' }
    for (const [k, v] of entries) map[k] = v
    return map
  }

  private quoted(q: string): Value {
    let out = ''
    this.i++
    while (this.i < this.s.length && this.s[this.i] !== q) {
      if (this.s[this.i] === '\\' && this.i + 1 < this.s.length) this.i++
      out += this.s[this.i]
      this.i++
    }
    if (this.s[this.i] !== q) throw new Error('unterminated string')
    this.i++
    return out
  }

  /** Text up to the next top-level delimiter — an unquoted string, a number, an enum value. */
  private atomText(stopAtColon = false): string {
    const start = this.i
    let depth = 0
    let quote: string | null = null
    for (; this.i < this.s.length; this.i++) {
      const c = this.s[this.i]!
      if (quote) {
        if (c === '\\') this.i++
        else if (c === quote) quote = null
        continue
      }
      if (c === "'" || c === '"') quote = c
      else if (c === '(' || c === '[' || c === '{') depth++
      else if (c === ')' || c === ']' || c === '}') {
        if (depth === 0) break
        depth--
      } else if (c === ',' && depth === 0) break
      else if (stopAtColon && c === ':' && depth === 0 && this.s[this.i + 1] === ' ') break
    }
    return this.s.slice(start, this.i).trim()
  }

  private separator(close: string): void {
    this.skipSpaces()
    if (this.s[this.i] === ',') {
      this.i++
      this.skipSpaces()
    } else if (this.s[this.i] !== close) {
      throw new Error(`expected , or ${close}`)
    }
  }

  private skipSpaces(): void {
    while (this.s[this.i] === ' ') this.i++
  }
}

function atom(text: string): Value {
  if (text === 'null') return null
  if (text === 'true') return true
  if (text === 'false') return false
  if (NUMBER.test(text)) {
    const n = Number(text)
    if (Number.isFinite(n) || text === 'NaN' || text.endsWith('Infinity')) return n
  }
  return text
}

function unquote(text: string): string {
  const q = text[0]
  return (q === "'" || q === '"') && text.endsWith(q) && text.length >= 2 ? text.slice(1, -1) : text
}

const OPAQUE = new Set(['DateTime', 'Duration', 'Uri'])

/**
 * Deep copy where every `$repr` object with readable structure is replaced
 * by that structure (its `$type` kept). Values already encoded from
 * `toJson()` pass through untouched.
 */
export function expandReprs(v: Value | undefined, depth = 0): Value | undefined {
  if (v === undefined || v === null || typeof v !== 'object' || depth > MAX_DEPTH) return v
  if (Array.isArray(v)) return v.map((item) => expandReprs(item, depth + 1) as Value)
  const o = v as ValueObject
  if (typeof o.$repr === 'string' && !OPAQUE.has(String(o.$type)) && !o.$redacted) {
    const parsed = parseRepr(o.$repr)
    if (parsed !== undefined) {
      if (isValueObject(parsed)) {
        const rest = { ...parsed }
        delete rest.$type
        return expandReprs({ $type: o.$type ?? parsed.$type, ...rest } as Value, depth + 1)
      }
      return { $type: o.$type, $value: expandReprs(parsed, depth + 1) } as Value
    }
    return v
  }
  const out: ValueObject = {}
  for (const [k, val] of Object.entries(o)) out[k] = expandReprs(val as Value, depth + 1) as Value
  return out as Value
}
