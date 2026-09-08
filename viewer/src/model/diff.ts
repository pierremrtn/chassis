// Structural diff between two encoded values (a state before and after a
// `stateChanged`). Paths are dotted: `entries.0.kcal`, `summary.value`.
import type { Value } from '../trace/types.gen'
import { isValueObject } from '../trace/value'

export type DiffKind = 'changed' | 'added' | 'removed'

export interface ValueDiff {
  /** Path → kind, for every leaf or subtree that differs. */
  changes: Map<string, DiffKind>
  /** Paths whose subtree contains a change (ancestors of changes). */
  touched: Set<string>
}

function childrenOf(v: Value): [string, Value][] | null {
  if (Array.isArray(v)) return v.map((item, i) => [String(i), item])
  if (isValueObject(v)) {
    // Opaque leaves: toString fallbacks, redacted or truncated markers.
    if ('$repr' in v || '$redacted' in v || '$truncated' in v) return null
    if ('$value' in v) return [['$value', v.$value as Value]]
    if (Array.isArray(v.$entries)) {
      return v.$entries.map((pair, i) => [String(i), pair as unknown as Value])
    }
    return Object.entries(v).filter(
      (e): e is [string, Value] => e[1] !== undefined && !e[0].startsWith('$') && e[0] !== 'omitted',
    )
  }
  return null
}

function leafEqual(a: Value, b: Value): boolean {
  if (a === b) return true
  if (isValueObject(a) && isValueObject(b)) {
    return a.$type === b.$type && a.$repr === b.$repr && a.$value === b.$value && a.$redacted === b.$redacted
  }
  return false
}

export function diffValues(before: Value | undefined, after: Value | undefined): ValueDiff {
  const changes = new Map<string, DiffKind>()
  const touched = new Set<string>()
  const mark = (path: string, kind: DiffKind) => {
    changes.set(path, kind)
    const parts = path.split('.')
    for (let i = 1; i < parts.length; i++) touched.add(parts.slice(0, i).join('.'))
    touched.add('')
  }
  const walk = (path: string, a: Value | undefined, b: Value | undefined) => {
    if (a === undefined && b !== undefined) return mark(path, 'added')
    if (a !== undefined && b === undefined) return mark(path, 'removed')
    if (a === undefined || b === undefined) return
    const ca = childrenOf(a)
    const cb = childrenOf(b)
    if (ca && cb) {
      const typeA = isValueObject(a) ? a.$type : 'List'
      const typeB = isValueObject(b) ? b.$type : 'List'
      if (typeA !== typeB) return mark(path, 'changed')
      const ma = new Map(ca)
      const mb = new Map(cb)
      for (const [k, va] of ma) {
        const child = path ? `${path}.${k}` : k
        if (!mb.has(k)) mark(child, 'removed')
        else walk(child, va, mb.get(k))
      }
      for (const [k] of mb) {
        if (!ma.has(k)) mark(path ? `${path}.${k}` : k, 'added')
      }
      return
    }
    if (ca || cb) return mark(path, 'changed')
    if (!leafEqual(a, b)) mark(path, 'changed')
  }
  walk('', before, after)
  return { changes, touched }
}

/** Top-level field names that changed (for "JournalState · 3 fields"). */
export function changedFields(diff: ValueDiff): string[] {
  const fields = new Set<string>()
  for (const path of diff.changes.keys()) {
    const head = path.split('.')[0]
    if (head) fields.add(head)
  }
  return [...fields]
}
