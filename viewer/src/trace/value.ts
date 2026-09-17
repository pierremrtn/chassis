// Helpers over the encoded `Value` shape (TRACE_FORMAT.md § Values).
import type { AsyncValue, Value, ValueObject } from './types.gen'

/** A value as carried by events: plain values and the Async shapes. */
export type ValueLike = Value | AsyncValue | undefined

export function isValueObject(v: unknown): v is ValueObject {
  return typeof v === 'object' && v !== null && !Array.isArray(v)
}

/** Keys of an object that are its fields (not `$type`, `$repr`, ...). */
export function fieldsOf(obj: ValueObject): [string, Value][] {
  return Object.entries(obj).filter(
    (e): e is [string, Value] => e[1] !== undefined && !e[0].startsWith('$') && e[0] !== 'omitted',
  )
}

/** Views any object-shaped value (plain or Async) as a ValueObject. */
export function asObject(v: ValueLike): ValueObject | null {
  return isValueObject(v) ? (v as unknown as ValueObject) : null
}

export type AsyncKind = 'data' | 'loading' | 'error'

export function asyncKindOf(v: ValueLike): AsyncKind | null {
  if (!isValueObject(v) || typeof v.$type !== 'string') return null
  if (v.$type.startsWith('AsyncData<')) return 'data'
  if (v.$type.startsWith('AsyncLoading<')) return 'loading'
  if (v.$type.startsWith('AsyncError<')) return 'error'
  return null
}

export function isAsyncError(v: ValueLike): boolean {
  return asyncKindOf(v) === 'error'
}

/** The display type of a value: `int`, `double`, `String`, `bool`, `null`, `List`, or `$type`. */
export function typeOf(v: ValueLike): string {
  if (v === null || v === undefined) return 'null'
  if (typeof v === 'boolean') return 'bool'
  if (typeof v === 'number') return Number.isInteger(v) ? 'int' : 'double'
  if (typeof v === 'string') return 'String'
  if (Array.isArray(v)) return 'List'
  const o = v as unknown as ValueObject
  if (o.$redacted) return 'redacted'
  return typeof o.$type === 'string' ? o.$type : 'Object'
}

/** Strips generic arguments: `AsyncData<Meal>` → `AsyncData`. */
export function baseType(type: string): string {
  const i = type.indexOf('<')
  return i === -1 ? type : type.slice(0, i)
}

/** The `T` of `AsyncData<T>` (or the whole name when there is no generic). */
export function genericArg(type: string): string {
  const i = type.indexOf('<')
  return i === -1 ? type : type.slice(i + 1, type.lastIndexOf('>'))
}

const MAX_INLINE = 48

/** The number of items a list-like value holds, if it is one. */
export function countOf(v: ValueLike): number | null {
  if (Array.isArray(v)) {
    const last = v[v.length - 1]
    if (isValueObject(last) && last.$truncated === 'items') {
      return v.length - 1 + (typeof last.omitted === 'number' ? last.omitted : 0)
    }
    return v.length
  }
  if (isValueObject(v) && v.$type === 'Map') {
    if (Array.isArray(v.$entries)) return v.$entries.length
    return fieldsOf(v).length
  }
  return null
}

/** A short, single-line rendering for tables and tree leaves. */
export function summarize(v: ValueLike, max = MAX_INLINE): string {
  if (v === null || v === undefined) return 'null'
  if (typeof v === 'boolean' || typeof v === 'number') return String(v)
  if (typeof v === 'string') {
    const quoted = `'${v.replace(/\n/g, '\\n')}'`
    return quoted.length > max ? `${quoted.slice(0, max - 1)}…'` : quoted
  }
  if (Array.isArray(v)) {
    const n = countOf(v) ?? v.length
    return `List (${n})`
  }
  const o = v as unknown as ValueObject
  if (o.$redacted) return '«redacted»'
  if (o.$truncated === 'depth') return `${typeOf(o)} …`
  const type = typeOf(o)
  const asyncKind = asyncKindOf(o)
  if (asyncKind === 'data') {
    const inner = (o as unknown as { value: Value }).value
    const n = countOf(inner)
    return n === null ? type : `${type} · ${n} ${n === 1 ? 'item' : 'items'}`
  }
  if (asyncKind === 'error') {
    const err = (o as unknown as { error: Value }).error
    return `${type} · ${typeOf(err)}`
  }
  if (asyncKind === 'loading') return type
  if (typeof o.$repr === 'string') {
    const repr = o.$repr
    if (type === 'DateTime' || type === 'Duration' || type === 'Uri') return repr
    const text = `${type}(${repr})`
    return text.length > max ? `${text.slice(0, max - 1)}…` : text
  }
  if ('$value' in o) return `${type} · ${summarize(o.$value, max)}`
  const n = fieldsOf(o).length
  return n === 0 ? type : `${type} · ${n} ${n === 1 ? 'field' : 'fields'}`
}

/**
 * The message of an error value: the first line of its `toString()` (`$repr`)
 * — a FlutterError carries its whole diagnostic there — or '' when it has none.
 */
export function errorMessage(err: ValueLike): string {
  const o = asObject(err)
  const repr = o && typeof o.$repr === 'string' ? o.$repr : ''
  const nl = repr.indexOf('\n')
  return (nl === -1 ? repr : repr.slice(0, nl)).trim()
}

/** A one-line description of an error value: `StateError · Bad state: ...`. */
export function describeError(err: ValueLike): string {
  const o = asObject(err)
  if (o) {
    const message = errorMessage(o)
    return message ? `${typeOf(o)} · ${message}` : typeOf(o)
  }
  return summarize(err)
}

export function asAsync(v: ValueLike): AsyncValue | null {
  return asyncKindOf(v) ? (v as unknown as AsyncValue) : null
}

/** The error value carried by an AsyncError, or null. */
export function errorOf(v: ValueLike): Value | null {
  if (asyncKindOf(v) !== 'error') return null
  return (v as unknown as { error: Value }).error
}

/** JSON text for "Copy payload". */
export function toJsonText(v: ValueLike): string {
  return JSON.stringify(v ?? null, null, 2)
}
