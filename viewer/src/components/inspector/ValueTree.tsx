import { ChevronDown, ChevronRight } from 'lucide-react'
import { useMemo, useState } from 'react'

import type { DiffKind, ValueDiff } from '../../model/diff'
import { expandReprs } from '../../trace/repr'
import type { Value } from '../../trace/types.gen'
import { countOf, fieldsOf, isValueObject, summarize, typeOf } from '../../trace/value'
import './value-tree.css'

export interface ValueTreeProps {
  value: Value | undefined
  /** Root label (a field name or a type). */
  label?: string
  /** How deep nodes start expanded. */
  expandDepth?: number
  /** Highlight changes: the diff and which side this tree shows. */
  diff?: ValueDiff
  side?: 'before' | 'after'
  /** Collapse unchanged subtrees when a diff is given. */
  collapseUnchanged?: boolean
}

export function ValueTree(props: ValueTreeProps) {
  // `toString()`-only objects are shown with the structure their text
  // carries; a diff passed in must have been computed on the same expansion.
  const value = useMemo(() => expandReprs(props.value), [props.value])
  return (
    <div className="vtree mono">
      <Node
        path=""
        name={props.label}
        value={value}
        depth={0}
        expandDepth={props.expandDepth ?? 2}
        diff={props.diff}
        side={props.side}
        collapseUnchanged={props.collapseUnchanged ?? true}
      />
    </div>
  )
}

function childrenOf(v: Value | undefined): [string, Value][] | null {
  if (Array.isArray(v)) return v.map((item, i) => [String(i), item])
  if (isValueObject(v)) {
    if ('$repr' in v || '$redacted' in v || '$truncated' in v) return null
    if ('$value' in v) return [['value', v.$value as Value]]
    if (Array.isArray(v.$entries)) {
      return v.$entries.map((pair, i) => [String(i), pair as unknown as Value])
    }
    return fieldsOf(v)
  }
  return null
}

function Node({
  path,
  name,
  value,
  depth,
  expandDepth,
  diff,
  side,
  collapseUnchanged,
}: {
  path: string
  name: string | undefined
  value: Value | undefined
  depth: number
  expandDepth: number
  diff?: ValueDiff
  side?: 'before' | 'after'
  collapseUnchanged: boolean
}) {
  const children = childrenOf(value)
  const change: DiffKind | undefined = diff?.changes.get(path)
  const touched = diff?.touched.has(path) ?? false
  const hidden = diff && side === 'before' && change === 'added'
  const hiddenAfter = diff && side === 'after' && change === 'removed'
  const defaultOpen = diff && collapseUnchanged ? touched || change !== undefined : depth < expandDepth
  const [open, setOpen] = useState(defaultOpen)
  if (hidden || hiddenAfter) return null

  const typeLabel = typeOf(value)
  const changeClass = change ? ` diff-${change}` : touched && diff ? ' diff-touched' : ''
  const count = countOf(value)

  if (children && children.length > 0) {
    const shownType = Array.isArray(value) ? `List (${count ?? children.length})` : isValueObject(value) && value.$type === 'Map' ? `Map (${count ?? children.length})` : typeLabel
    return (
      <div className={`vtree__node${changeClass}`}>
        <button className="vtree__row" onClick={() => setOpen(!open)}>
          <span className="vtree__chev">{open ? <ChevronDown /> : <ChevronRight />}</span>
          {name !== undefined && <span className="vtree__key">{name}:</span>}
          <span className="vtree__type">{shownType}</span>
          {!open && <span className="vtree__peek">{peek(children)}</span>}
        </button>
        {open && (
          <div className="vtree__children">
            {children.map(([k, v]) => (
              <Node
                key={k}
                path={path ? `${path}.${k}` : k}
                name={k}
                value={v}
                depth={depth + 1}
                expandDepth={expandDepth}
                diff={diff}
                side={side}
                collapseUnchanged={collapseUnchanged}
              />
            ))}
          </div>
        )}
      </div>
    )
  }
  return (
    <div className={`vtree__node leaf${changeClass}`}>
      <span className="vtree__row static">
        <span className="vtree__chev" />
        {name !== undefined && <span className="vtree__key">{name}:</span>}
        <Leaf value={value} />
      </span>
    </div>
  )
}

function peek(children: [string, Value][]): string {
  const parts = children.slice(0, 3).map(([k, v]) => `${k}: ${summarize(v, 18)}`)
  return `{ ${parts.join(', ')}${children.length > 3 ? ', …' : ''} }`
}

export function Leaf({ value }: { value: Value | undefined }) {
  if (value === null || value === undefined) return <span className="v-null">null</span>
  if (typeof value === 'boolean') return <span className="v-bool">{String(value)}</span>
  if (typeof value === 'number') return <span className="v-num">{String(value)}</span>
  if (typeof value === 'string') {
    // Multi-line text (a stack trace) reads as lines, not as one quoted string.
    if (value.includes('\n')) return <pre className="v-block">{value}</pre>
    return <span className="v-str">{summarize(value, 200)}</span>
  }
  if (Array.isArray(value)) return <span className="vtree__type">List (0)</span>
  if (value.$redacted) return <span className="v-redacted">«redacted»</span>
  if (value.$truncated) return <span className="v-null">{typeOf(value)} … truncated ({value.$truncated})</span>
  if (typeof value.$repr === 'string') {
    const type = typeOf(value)
    if (type === 'DateTime' || type === 'Duration' || type === 'Uri') {
      return <span className="v-str">{value.$repr}</span>
    }
    return (
      <span>
        <span className="vtree__type">{type}</span>
        <span className="v-repr">({value.$repr})</span>
      </span>
    )
  }
  return <span className="vtree__type">{typeOf(value)}</span>
}
