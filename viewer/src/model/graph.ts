// The architectural graph shown on the map: nodes (ViewModels, messages,
// handlers, ports, implementations) and typed edges, each with a
// provenance — `inferred` (static map only), `confirmed` (static and
// observed at runtime), `runtime-only` (observed, absent from the static
// map — a blind spot of the static analysis, worth a distinct color).
//
// Two sources feed it: the session (runtime — dispatches, the header's
// handler registry) and an optional static map (`map.json`, produced by
// chassis_builder's `chassis_map` builder — see MAP_FORMAT.md there).
import type { SessionModel } from './session'
import { median } from './session'

export type NodeKind =
  | 'viewModel'
  | 'command'
  | 'readQuery'
  | 'watchQuery'
  | 'handler'
  | 'port'
  | 'implementation'

export const NODE_KINDS: NodeKind[] = [
  'viewModel',
  'command',
  'readQuery',
  'watchQuery',
  'handler',
  'port',
  'implementation',
]

/** Column of each kind on the map, left to right. */
export const LAYER_OF: Record<NodeKind, number> = {
  viewModel: 0,
  command: 1,
  readQuery: 1,
  watchQuery: 1,
  handler: 2,
  port: 3,
  implementation: 4,
}

export const LAYER_TITLES = ['ViewModels', 'Messages', 'Handlers', 'Ports', 'Implementations']

export type EdgeKind = 'dispatches' | 'handledBy' | 'dependsOn' | 'implementedBy'
export type Provenance = 'inferred' | 'confirmed' | 'runtime-only'

export interface SourceRef {
  file: string
  line?: number
}

export interface GraphNode {
  id: string
  kind: NodeKind
  name: string
  feature?: string
  stateType?: string
  eventType?: string
  resultType?: string
  source?: SourceRef
  /** Present in the static map. */
  static: boolean
  /** Observed in the session (or registered in its handler registry). */
  runtime: boolean
}

export interface GraphEdge {
  id: string
  from: string
  to: string
  kind: EdgeKind
  provenance: Provenance
}

export interface NodeStats {
  dispatches: number
  errors: number
  inflight: number
  watches: number
  durations: number[]
}

export interface Graph {
  nodes: Map<string, GraphNode>
  edges: Map<string, GraphEdge>
  stats: Map<string, NodeStats>
  features: string[]
  hasStaticMap: boolean
}

// ── Static map (map.json) ───────────────────────────────────────────────

export interface StaticMapNode {
  id: string
  kind: NodeKind
  name: string
  feature?: string
  stateType?: string
  eventType?: string
  resultType?: string
  source?: SourceRef
}

export interface StaticMapEdge {
  from: string
  to: string
  kind: EdgeKind
}

export interface StaticMap {
  format: 'chassis-map'
  version: number
  package?: string
  generatedAt?: string
  nodes: StaticMapNode[]
  edges: StaticMapEdge[]
}

export function parseStaticMap(json: unknown): StaticMap {
  if (typeof json !== 'object' || json === null) throw new Error('map must be an object')
  const map = json as Partial<StaticMap>
  if (map.format !== 'chassis-map') throw new Error(`not a chassis-map (format: ${String(map.format)})`)
  if (typeof map.version !== 'number' || map.version > 1) {
    throw new Error(`unsupported chassis-map version ${String(map.version)}`)
  }
  return {
    format: 'chassis-map',
    version: map.version,
    package: map.package,
    generatedAt: map.generatedAt,
    nodes: Array.isArray(map.nodes) ? map.nodes : [],
    edges: Array.isArray(map.edges) ? map.edges : [],
  }
}

// ── Ids ─────────────────────────────────────────────────────────────────

export const vmNodeId = (type: string) => `vm:${type}`
export const msgNodeId = (type: string) => `msg:${type}`
export const handlerNodeId = (type: string) => `handler:${type}`
export const edgeId = (from: string, to: string) => `${from}→${to}`

function kindOfMessage(kind: 'command' | 'read' | 'watch'): NodeKind {
  return kind === 'command' ? 'command' : kind === 'read' ? 'readQuery' : 'watchQuery'
}

export function isMessageKind(kind: NodeKind): boolean {
  return kind === 'command' || kind === 'readQuery' || kind === 'watchQuery'
}

function emptyStats(): NodeStats {
  return { dispatches: 0, errors: 0, inflight: 0, watches: 0, durations: [] }
}

// ── Build ───────────────────────────────────────────────────────────────

export function buildGraph(model: SessionModel | null, staticMap: StaticMap | null): Graph {
  const nodes = new Map<string, GraphNode>()
  const edges = new Map<string, GraphEdge>()
  const stats = new Map<string, NodeStats>()

  const node = (id: string, kind: NodeKind, name: string): GraphNode => {
    let n = nodes.get(id)
    if (!n) {
      n = { id, kind, name, static: false, runtime: false }
      nodes.set(id, n)
    }
    return n
  }
  const edge = (from: string, to: string, kind: EdgeKind): GraphEdge => {
    const id = edgeId(from, to)
    let e = edges.get(id)
    if (!e) {
      e = { id, from, to, kind, provenance: 'inferred' }
      edges.set(id, e)
    }
    return e
  }
  const statsOf = (id: string): NodeStats => {
    let s = stats.get(id)
    if (!s) {
      s = emptyStats()
      stats.set(id, s)
    }
    return s
  }

  // 1. Static map.
  if (staticMap) {
    for (const sn of staticMap.nodes) {
      const n = node(sn.id, sn.kind, sn.name)
      n.static = true
      n.feature = sn.feature
      n.stateType = sn.stateType
      n.eventType = sn.eventType
      n.resultType = sn.resultType
      n.source = sn.source
    }
    for (const se of staticMap.edges) {
      if (!nodes.has(se.from) || !nodes.has(se.to)) continue
      edge(se.from, se.to, se.kind).provenance = 'inferred'
    }
  }
  // Runtime edges are `confirmed` when the static map agrees, `runtime-only`
  // when it exists but lacks them, and — with no static map at all —
  // `confirmed` (observed is real; there is nothing to contradict).
  const staticEdgeIds = new Set((staticMap?.edges ?? []).map((e) => edgeId(e.from, e.to)))
  const observe = (from: string, to: string, kind: EdgeKind) => {
    const e = edge(from, to, kind)
    e.provenance = !staticMap || staticEdgeIds.has(e.id) ? 'confirmed' : 'runtime-only'
  }

  if (model) {
    // 2. Handler registry: messages + handlers known to the mediator.
    for (const [message, { handler, kind }] of model.handlers) {
      const m = node(msgNodeId(message), kindOfMessage(kind), message)
      m.runtime = true
      const h = node(handlerNodeId(handler), 'handler', handler)
      h.runtime = true
      // Registered but maybe never dispatched: structural truth, shown as
      // inferred (dashed) until a dispatch confirms it.
      edge(msgNodeId(message), handlerNodeId(handler), 'handledBy')
    }
    // 3. Observed flows.
    for (const flow of model.flows.values()) {
      const vmId = vmNodeId(flow.vm.type)
      const v = node(vmId, 'viewModel', flow.vm.type)
      v.runtime = true
      const mId = msgNodeId(flow.messageType)
      const m = node(mId, kindOfMessage(flow.kind), flow.messageType)
      m.runtime = true
      observe(vmId, mId, 'dispatches')
      if (flow.handler) {
        const hId = handlerNodeId(flow.handler)
        const h = node(hId, 'handler', flow.handler)
        h.runtime = true
        if (flow.sentAt !== undefined || flow.kind === 'watch') observe(mId, hId, 'handledBy')
      }
      // Stats: per VM type, message, handler.
      const targets = [vmId, mId, ...(flow.handler ? [handlerNodeId(flow.handler)] : [])]
      for (const id of targets) {
        const s = statsOf(id)
        if (flow.kind === 'watch') {
          s.watches++
        } else {
          s.dispatches++
          if (flow.status === 'inflight') s.inflight++
          if (flow.durationUs !== undefined) s.durations.push(flow.durationUs)
        }
        if (flow.error) s.errors++
      }
    }
    // ViewModels that never dispatched still exist.
    for (const track of model.tracks.values()) {
      node(vmNodeId(track.vm.type), 'viewModel', track.vm.type).runtime = true
    }
  }

  const features = [...new Set([...nodes.values()].map((n) => n.feature).filter((f): f is string => !!f))].sort()
  return { nodes, edges, stats, features, hasStaticMap: staticMap !== null }
}

export function medianDuration(stats: NodeStats | undefined): number | undefined {
  return stats ? median(stats.durations) : undefined
}

// ── Neighborhood queries ────────────────────────────────────────────────

export function neighborsOf(graph: Graph, id: string): Set<string> {
  const out = new Set<string>()
  for (const e of graph.edges.values()) {
    if (e.from === id) out.add(e.to)
    if (e.to === id) out.add(e.from)
  }
  return out
}

/** Every node reachable from `id` following edges in both directions. */
export function reachableFrom(graph: Graph, id: string): Set<string> {
  const seen = new Set<string>([id])
  const queue = [id]
  while (queue.length) {
    const cur = queue.pop()!
    for (const e of graph.edges.values()) {
      const next = e.from === cur ? e.to : e.to === cur ? e.from : null
      if (next && !seen.has(next)) {
        seen.add(next)
        queue.push(next)
      }
    }
  }
  return seen
}

/** Downstream only (VM → messages → handlers → ports → impls). */
export function downstreamOf(graph: Graph, id: string): Set<string> {
  const seen = new Set<string>([id])
  const queue = [id]
  while (queue.length) {
    const cur = queue.pop()!
    for (const e of graph.edges.values()) {
      if (e.from === cur && !seen.has(e.to)) {
        seen.add(e.to)
        queue.push(e.to)
      }
    }
  }
  return seen
}

// ── Layout: fixed columns, barycenter ordering ─────────────────────────

export interface LayoutNode {
  id: string
  x: number
  y: number
  layer: number
}

export const NODE_W = 212
export const NODE_H = 34
export const COL_GAP = 120
export const ROW_GAP = 14

/**
 * Places nodes in their kind's column and orders each column to reduce
 * crossings (barycenter of the neighbors in adjacent columns, a few
 * passes). Deterministic, no external layout engine: the map is a strict
 * left-to-right pipeline.
 *
 * `ranks` makes the layout stable across updates: a node that already has
 * a rank keeps its place relative to the other ranked nodes of its column,
 * whatever new edges arrive; a new node is slotted between the ranked
 * neighbors it would have had in the ideal ordering, and gets a rank of
 * its own. Pass the same map on every call (the function mutates it).
 */
export function layoutGraph(
  graph: Graph,
  visible: Set<string>,
  order?: Map<string, number>,
  ranks?: Map<string, number>,
): Map<string, LayoutNode> {
  const columns: string[][] = [[], [], [], [], []]
  for (const n of graph.nodes.values()) {
    if (!visible.has(n.id)) continue
    columns[LAYER_OF[n.kind]]!.push(n.id)
  }
  const initialIndex = (id: string) => order?.get(id) ?? 0
  for (const col of columns) {
    col.sort((a, b) => initialIndex(a) - initialIndex(b) || a.localeCompare(b))
  }
  const position = new Map<string, number>()
  const reindex = () => {
    for (const col of columns) col.forEach((id, i) => position.set(id, i))
  }
  reindex()
  const adjacent = (id: string, layer: number): number[] => {
    const out: number[] = []
    for (const e of graph.edges.values()) {
      if (!visible.has(e.from) || !visible.has(e.to)) continue
      if (e.from === id) {
        const p = position.get(e.to)
        if (p !== undefined && LAYER_OF[graph.nodes.get(e.to)!.kind] === layer) out.push(p)
      } else if (e.to === id) {
        const p = position.get(e.from)
        if (p !== undefined && LAYER_OF[graph.nodes.get(e.from)!.kind] === layer) out.push(p)
      }
    }
    return out
  }
  const sweep = (from: number, to: number, step: number) => {
    for (let layer = from; layer !== to; layer += step) {
      const col = columns[layer]!
      const ref = layer - step
      const bary = new Map<string, number>()
      col.forEach((id, i) => {
        const adj = adjacent(id, ref)
        bary.set(id, adj.length ? adj.reduce((a, b) => a + b, 0) / adj.length : i)
      })
      col.sort((a, b) => bary.get(a)! - bary.get(b)! || a.localeCompare(b))
      reindex()
    }
  }
  for (let pass = 0; pass < 3; pass++) {
    sweep(1, 5, 1)
    sweep(3, -1, -1)
  }
  // Stability: ranked nodes keep their order; newcomers are slotted between
  // the ranked nodes surrounding them in the ideal order just computed.
  if (ranks) {
    for (const col of columns) {
      const ideal = col.slice()
      for (let i = 0; i < ideal.length; i++) {
        const id = ideal[i]!
        if (ranks.has(id)) continue
        let before: number | undefined
        for (let j = i - 1; j >= 0; j--) {
          const r = ranks.get(ideal[j]!)
          if (r !== undefined) {
            before = r
            break
          }
        }
        let after: number | undefined
        for (let j = i + 1; j < ideal.length; j++) {
          const r = ranks.get(ideal[j]!)
          if (r !== undefined) {
            after = r
            break
          }
        }
        ranks.set(
          id,
          before !== undefined && after !== undefined
            ? (before + after) / 2
            : before !== undefined
              ? before + 1
              : after !== undefined
                ? after - 1
                : i,
        )
      }
      col.sort((a, b) => ranks.get(a)! - ranks.get(b)! || a.localeCompare(b))
    }
  }
  // Columns are top-aligned: a node joining the tallest column must not
  // shift every other column.
  const layout = new Map<string, LayoutNode>()
  columns.forEach((col, layer) => {
    col.forEach((id, i) => {
      layout.set(id, { id, layer, x: layer * (NODE_W + COL_GAP), y: i * (NODE_H + ROW_GAP) })
    })
  })
  return layout
}
