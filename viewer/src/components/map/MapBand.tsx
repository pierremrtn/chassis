import {
  Background,
  BackgroundVariant,
  Controls,
  Handle,
  Position,
  ReactFlow,
  ReactFlowProvider,
  useReactFlow,
  type Edge,
  type Node,
  type NodeProps,
} from '@xyflow/react'
import '@xyflow/react/dist/style.css'
import { Map as MapIcon, X } from 'lucide-react'
import { useEffect, useMemo, useRef, useState } from 'react'

import {
  buildGraph,
  downstreamOf,
  edgeId,
  layoutGraph,
  neighborsOf,
  NODE_H,
  NODE_W,
  presentLayers,
  staticMapFor,
  vmNodeId,
  msgNodeId,
  handlerNodeId,
  type Graph,
  type GraphEdge,
  type GraphNode,
  type NodeKind,
} from '../../model/graph'
import { tracksOf, type Flow } from '../../model/session'
import { useStore, type MapShow } from '../../store/store'
import { formatClock } from '../../trace/time'
import { isAsyncError } from '../../trace/value'
import { Band } from '../bands/Band'
import { MapEdgeView, TRAVEL_US, type Trip } from './MapEdge'
import './map.css'

// The map's columns. A port (interface) that has an implementation is not
// shown — its handlers point straight at the implementation — so ports and
// implementations share the last column.
const VIEW_LAYER_OF: Record<NodeKind, number> = {
  viewModel: 0,
  command: 1,
  readQuery: 1,
  watchQuery: 1,
  handler: 2,
  port: 3,
  implementation: 3,
}
const VIEW_LAYER_TITLES = ['ViewModels', 'Messages', 'Handlers', 'Dependencies']
/** How long a finished run, or a watch emission, stays lit on the map. */
const HOLD_US = 500_000
/** The header's column toggles: one per column, over the node kinds it holds. */
const COLUMN_KINDS: { label: string; kinds: NodeKind[] }[] = [
  { label: 'ViewModels', kinds: ['viewModel'] },
  { label: 'Messages', kinds: ['command', 'readQuery', 'watchQuery'] },
  { label: 'Handlers', kinds: ['handler'] },
  { label: 'Dependencies', kinds: ['port', 'implementation'] },
]
const SHOW_MODES: { id: MapShow; label: string; title: string }[] = [
  { id: 'all', label: 'All', title: 'The whole architecture, used or not' },
  { id: 'used', label: 'Used', title: 'What the session had created or dispatched by the playhead' },
  { id: 'active', label: 'Active', title: 'The ViewModels alive at the playhead, with what they dispatched' },
]

/** The graph as drawn: ports with an implementation folded into it. */
function collapsePorts(graph: Graph): Graph {
  const impls = new Map<string, string[]>()
  for (const e of graph.edges.values()) {
    if (e.kind !== 'implementedBy' || graph.nodes.get(e.from)?.kind !== 'port') continue
    impls.set(e.from, [...(impls.get(e.from) ?? []), e.to])
  }
  if (impls.size === 0) return graph
  const nodes = new Map([...graph.nodes].filter(([id]) => !impls.has(id)))
  const edges = new Map<string, GraphEdge>()
  for (const e of graph.edges.values()) {
    if (impls.has(e.from)) continue
    if (impls.has(e.to)) {
      for (const impl of impls.get(e.to)!) {
        const id = edgeId(e.from, impl)
        if (!edges.has(id)) edges.set(id, { id, from: e.from, to: impl, kind: 'dependsOn', provenance: e.provenance })
      }
      continue
    }
    edges.set(e.id, e)
  }
  return { ...graph, nodes, edges }
}

/**
 * The graph without the nodes of hidden columns: an edge into a hidden
 * node continues to whatever visible node it reaches, so hiding Messages
 * links a ViewModel straight to its handlers.
 */
function bypassHidden(graph: Graph, kinds: Set<NodeKind>): Graph {
  const keep = (id: string) => kinds.has(graph.nodes.get(id)!.kind)
  if ([...graph.nodes.values()].every((n) => kinds.has(n.kind))) return graph
  const out = new Map<string, GraphEdge[]>()
  for (const e of graph.edges.values()) out.set(e.from, [...(out.get(e.from) ?? []), e])
  const nodes = new Map([...graph.nodes].filter(([id]) => keep(id)))
  const edges = new Map<string, GraphEdge>()
  for (const from of nodes.keys()) {
    const seen = new Set<string>()
    const walk = (id: string, via: GraphEdge) => {
      for (const e of out.get(id) ?? []) {
        if (seen.has(e.to)) continue
        seen.add(e.to)
        if (keep(e.to)) {
          const eid = edgeId(from, e.to)
          if (!edges.has(eid)) edges.set(eid, { id: eid, from, to: e.to, kind: via.kind, provenance: via.provenance })
        } else {
          walk(e.to, via)
        }
      }
    }
    for (const e of out.get(from) ?? []) {
      if (keep(e.to)) {
        edges.set(e.id, e)
      } else {
        seen.add(e.to)
        walk(e.to, e)
      }
    }
  }
  return { ...graph, nodes, edges }
}

type MapNodeData = {
  node: GraphNode
  selected: boolean
  dimmed: boolean
  inflight: number
  /** A watch subscription on this node is alive at the playhead. */
  watching: boolean
  /**
   * ViewModels: the seq of the latest state change since the session was
   * opened (0 = none). A new value re-keys the ping element, which restarts
   * its one-shot animation.
   */
  ping: number
}

const MESSAGE_KINDS = new Set<NodeKind>(['command', 'readQuery', 'watchQuery'])

/**
 * The silhouette of a message node: the instance boxes' rounded rectangle
 * with a notch cut into its left side — a message is a type that travels,
 * not a thing that lives. Drawn as SVG so the outline follows the notch.
 */
function MessageShape() {
  const W = NODE_W
  const H = NODE_H
  const r = 6
  const depth = 9
  const half = 6
  const mid = H / 2
  const outline = [
    `M ${r} 0.5`,
    `H ${W - r}`,
    `A ${r - 0.5} ${r - 0.5} 0 0 1 ${W - 0.5} ${r}`,
    `V ${H - r}`,
    `A ${r - 0.5} ${r - 0.5} 0 0 1 ${W - r} ${H - 0.5}`,
    `H ${r}`,
    `A ${r - 0.5} ${r - 0.5} 0 0 1 0.5 ${H - r}`,
    `V ${mid + half}`,
    `L ${depth} ${mid}`,
    `L 0.5 ${mid - half}`,
    `V ${r}`,
    `A ${r - 0.5} ${r - 0.5} 0 0 1 ${r} 0.5`,
    'Z',
  ].join(' ')
  // The kind's color along the left edge, as the bar of the other nodes.
  const accent = `M 2 ${r + 1} V ${mid - half + 0.5} L ${depth + 0.5} ${mid} L 2 ${mid + half - 0.5} V ${H - r - 1}`
  return (
    <svg className="mapNode__shape" width={W} height={H} viewBox={`0 0 ${W} ${H}`} aria-hidden="true">
      <path className="mapNode__outline" d={outline} />
      <path className="mapNode__accent" d={accent} />
    </svg>
  )
}

function MapNodeView({ data }: NodeProps<Node<MapNodeData>>) {
  const { node, selected, dimmed, inflight, watching, ping } = data
  const message = MESSAGE_KINDS.has(node.kind)
  return (
    <div
      className={`mapNode k-${node.kind}${message ? ' message' : ''}${selected ? ' selected' : ''}${dimmed ? ' dimmed' : ''}${inflight ? ' inflight' : ''}${watching ? ' watching' : ''}${node.runtime ? '' : ' static-only'}`}
      style={{ width: NODE_W, height: NODE_H }}
      title={`${node.name}${node.feature ? ` · ${node.feature}` : ''}${node.runtime ? '' : ' · not observed in this session'}`}
    >
      <Handle type="target" position={Position.Left} className="mapNode__handle" />
      {message ? <MessageShape /> : <span className="mapNode__bar" />}
      <span className="mapNode__name mono">{node.name}</span>
      {inflight > 0 ? <span className="mapNode__halo" /> : watching ? <span className="mapNode__halo watch" /> : null}
      {ping > 0 && <span key={ping} className="mapNode__ping" />}
      <Handle type="source" position={Position.Right} className="mapNode__handle" />
    </div>
  )
}

function LayerTitleView({ data }: NodeProps<Node<{ title: string }>>) {
  return <div className="mapLayerTitle">{data.title}</div>
}

const nodeTypes = { mapNode: MapNodeView, layerTitle: LayerTitleView }
const edgeTypes = { mapEdge: MapEdgeView }
const NO_TRIPS: Trip[] = []
const COLOR = { command: '#e2a640', read: '#4f8ff0', watch: '#9d6ef2', success: '#4ccb8d', error: '#ee5566' }

export function MapBand() {
  return (
    <ReactFlowProvider>
      <MapBandInner />
    </ReactFlowProvider>
  )
}

function MapBandInner() {
  const model = useStore((s) => s.model)!
  const version = useStore((s) => s.modelVersion)
  const staticMap = useStore((s) => s.staticMap)
  const layout = useStore((s) => s.bands.map)
  const toggleBand = useStore((s) => s.toggleBand)
  const maximizeBand = useStore((s) => s.maximizeBand)
  const selection = useStore((s) => s.selection)
  const select = useStore((s) => s.select)
  const filters = useStore((s) => s.filters)
  const setFilters = useStore((s) => s.setFilters)
  const mapFocus = useStore((s) => s.mapFocus)
  const playhead = useStore((s) => s.playhead)
  const playing = useStore((s) => s.playing)
  const mode = useStore((s) => s.mode)
  const loadStaticMapText = useStore((s) => s.loadStaticMapText)
  // The overview shows the architecture, not a moment: no playhead filter,
  // nothing in flight, no pings, no trips.
  const live = mode === 'debug'
  const [noticeDismissed, setNoticeDismissed] = useState(false)
  const mapFileInput = useRef<HTMLInputElement>(null)
  const mapEl = useRef<HTMLDivElement>(null)
  const rf = useReactFlow()
  // `useReactFlow()` returns a new object once the viewport initializes
  // (right after the first render): effects that fit the view must not
  // depend on that identity, or their first timer is cancelled.
  const rfRef = useRef(rf)
  rfRef.current = rf
  // Layout ranks (see layoutGraph) and the ping baseline live as long as
  // the session: states already there when it opened do not ping.
  const ranks = useRef<{ sessionId: string; map: Map<string, number>; baselineSeq: number } | null>(null)
  if (!ranks.current || ranks.current.sessionId !== model.id) {
    ranks.current = { sessionId: model.id, map: new Map(), baselineSeq: model.lastSeq }
  }

  const full: Graph = useMemo(() => collapsePorts(buildGraph(model, staticMapFor(model, staticMap))), [model, version, staticMap])
  const graph: Graph = useMemo(() => bypassHidden(full, filters.nodeKinds), [full, filters.nodeKinds])
  // The timeline is the time control: the map shows the app at the playhead
  // — exactly, so the event just picked is on it; to the 100 ms while
  // playing, so playback does not relayout on every tick.
  const t = playhead === null ? model.endT : playing ? Math.floor(playhead / 100_000) * 100_000 : playhead

  // What the session had touched by `t` — `used`: every ViewModel created,
  // message dispatched, handler invoked, and their dependencies; `active`:
  // the same, from the ViewModels alive at `t` only.
  const shown = useMemo(() => {
    if (!live || filters.mapShow === 'all') return null
    const out = new Set<string>()
    const handlers = new Set<string>()
    for (const track of model.tracks.values()) {
      if (track.createdAt !== undefined && track.createdAt > t) continue
      if (filters.mapShow === 'active' && track.disposedAt !== undefined && track.disposedAt <= t) continue
      out.add(vmNodeId(track.vm.type))
      for (const f of track.flows) {
        if (f.requestedAt > t) continue
        out.add(msgNodeId(f.messageType))
        if (f.handler) handlers.add(handlerNodeId(f.handler))
      }
    }
    for (const h of handlers) for (const id of downstreamOf(full, h)) out.add(id)
    return out
  }, [full, model, version, filters.mapShow, t, live])

  const visible = useMemo(() => {
    const out = new Set<string>()
    for (const n of graph.nodes.values()) {
      if (shown && !shown.has(n.id)) continue
      out.add(n.id)
    }
    return out
  }, [graph, shown])

  // Selection-derived highlight. `selected` gets the white border; `lit`
  // stays bright while everything else dims. A node or ViewModel picked by
  // hand lights its neighbors — the way to explore the wiring. A flow or an
  // event lights exactly its path: the ViewModel, the message, the handler
  // and what the handler depends on — not every other user of that message.
  const { selectedNodeIds, litNodeIds } = useMemo(() => {
    const selected = new Set<string>()
    const lit = new Set<string>()
    if (!selection) return { selectedNodeIds: selected, litNodeIds: lit }
    if (selection.type === 'node' || selection.type === 'vm') {
      const id = selection.type === 'node' ? selection.id : vmNodeId(model.tracks.get(selection.key)?.vm.type ?? '')
      if (graph.nodes.has(id)) {
        selected.add(id)
        lit.add(id)
        for (const n of neighborsOf(graph, id)) lit.add(n)
      }
      return { selectedNodeIds: selected, litNodeIds: lit }
    }
    const flow =
      selection.type === 'flow'
        ? model.flows.get(selection.id)
        : (() => {
            const ev = model.events.find((e) => e.seq === selection.seq)
            if (!ev) return undefined
            if ('dispatchId' in ev && ev.dispatchId !== undefined) return model.flows.get(ev.dispatchId)
            if ('vm' in ev && ev.vm) selected.add(vmNodeId(ev.vm.type))
            return undefined
          })()
    if (flow) {
      selected.add(vmNodeId(flow.vm.type))
      selected.add(msgNodeId(flow.messageType))
      if (flow.handler) {
        const h = handlerNodeId(flow.handler)
        selected.add(h)
        for (const n of downstreamOf(graph, h)) lit.add(n)
      }
    }
    for (const id of selected) if (graph.nodes.has(id)) lit.add(id)
    return { selectedNodeIds: selected, litNodeIds: lit }
  }, [selection, model, version, graph])

  // Runs and reads in flight at `t` light their path up.
  // Lit at t: runs in flight — held a moment past their result, so a fast
  // handler still shows while playing — and the watch subscriptions alive
  // at t, which pulse on an emission.
  const inflight = useMemo(() => {
    const counts = new Map<string, number>()
    const edges = new Set<string>()
    const watching = new Set<string>()
    const watchEdges = new Set<string>()
    const pulse = new Set<string>()
    let label: string | null = null
    let watches = 0
    const nodesOf = (f: Flow) => [msgNodeId(f.messageType), ...(f.handler ? [handlerNodeId(f.handler)] : [])]
    const pathOf = (f: Flow): string[] => {
      const v = vmNodeId(f.vm.type)
      const m = msgNodeId(f.messageType)
      const ids = [edgeId(v, m)]
      if (f.handler) {
        const h = handlerNodeId(f.handler)
        ids.push(edgeId(m, h), edgeId(v, h))
      }
      return ids
    }
    for (const f of model.flows.values()) {
      if (f.kind === 'watch') {
        if (f.requestedAt > t || (f.endedAt !== undefined && f.endedAt <= t)) continue
        watches++
        for (const id of nodesOf(f)) watching.add(id)
        for (const id of pathOf(f)) watchEdges.add(id)
        if (f.emissions.some((em) => em.t <= t && em.t > t - HOLD_US)) for (const id of pathOf(f)) pulse.add(id)
        continue
      }
      if (f.sentAt === undefined || f.sentAt > t) continue
      const end = f.resultAt ?? f.endedAt
      const shown = end === undefined ? f.status === 'inflight' : Math.max(end, f.sentAt + HOLD_US) > t
      if (!shown) continue
      for (const id of nodesOf(f)) counts.set(id, (counts.get(id) ?? 0) + 1)
      for (const id of pathOf(f)) edges.add(id)
      label = `#${f.id}`
    }
    return { counts, edges, watching, watchEdges, pulse, label, watches }
  }, [model, version, t])

  // Every message's journey, per edge: out to the handler when dispatched,
  // back with the result; a watch out once, back on every emission. The
  // bypass edge (Messages hidden) carries the whole journey at once.
  const tripsByEdge = useMemo(() => {
    const byEdge = new Map<string, Trip[]>()
    const add = (edge: string, trip: Trip) => {
      const list = byEdge.get(edge)
      if (list) list.push(trip)
      else byEdge.set(edge, [trip])
    }
    const D = TRAVEL_US
    for (const f of model.flows.values()) {
      const v = vmNodeId(f.vm.type)
      const m = msgNodeId(f.messageType)
      const h = f.handler ? handlerNodeId(f.handler) : null
      const out = (t0: number, color: string) => {
        add(edgeId(v, m), { t0, t1: t0 + D, dir: 1, color })
        if (h) {
          add(edgeId(m, h), { t0: t0 + D, t1: t0 + 2 * D, dir: 1, color })
          add(edgeId(v, h), { t0, t1: t0 + 2 * D, dir: 1, color })
        }
      }
      const back = (t0: number, color: string) => {
        if (h) {
          add(edgeId(m, h), { t0, t1: t0 + D, dir: -1, color })
          add(edgeId(v, m), { t0: t0 + D, t1: t0 + 2 * D, dir: -1, color })
          add(edgeId(v, h), { t0, t1: t0 + 2 * D, dir: -1, color })
        } else {
          add(edgeId(v, m), { t0, t1: t0 + D, dir: -1, color })
        }
      }
      if (f.kind === 'watch') {
        out(f.requestedAt, COLOR.watch)
        for (const em of f.emissions) back(em.t, isAsyncError(em.state) ? COLOR.error : COLOR.watch)
      } else {
        if (f.sentAt !== undefined) out(f.sentAt, f.kind === 'command' ? COLOR.command : COLOR.read)
        if (f.resultAt !== undefined) back(f.resultAt, f.error ? COLOR.error : COLOR.success)
      }
    }
    for (const list of byEdge.values()) list.sort((a, b) => a.t0 - b.t0)
    return byEdge
  }, [model, version])

  // Latest state change per ViewModel type, for the ping (live only: the
  // baseline is the session as it was when opened).
  const pings = useMemo(() => {
    const out = new Map<string, number>()
    const baseline = ranks.current?.baselineSeq ?? 0
    for (const track of model.tracks.values()) {
      const last = track.states[track.states.length - 1]
      if (!last || last.seq <= baseline) continue
      const id = vmNodeId(track.vm.type)
      out.set(id, Math.max(out.get(id) ?? 0, last.seq))
    }
    return out
  }, [model, version])

  const { nodes, edges } = useMemo(() => {
    const order = new Map<string, number>()
    tracksOf(model).forEach((tr, i) => {
      if (!order.has(vmNodeId(tr.vm.type))) order.set(vmNodeId(tr.vm.type), i)
    })
    const pos = layoutGraph(graph, visible, order, ranks.current!.map, VIEW_LAYER_OF)
    const nodes: Node[] = []
    presentLayers(graph, visible, VIEW_LAYER_OF).forEach((layer, column) => {
      nodes.push({
        id: `layer:${layer}`,
        type: 'layerTitle',
        position: { x: column * (NODE_W + 120), y: -44 },
        data: { title: VIEW_LAYER_TITLES[layer]! },
        selectable: false,
        draggable: false,
      })
    })
    const anyHighlight = litNodeIds.size > 0
    for (const [id, p] of pos) {
      const gn = graph.nodes.get(id)!
      nodes.push({
        id,
        type: 'mapNode',
        position: { x: p.x, y: p.y },
        data: {
          node: gn,
          selected: selectedNodeIds.has(id),
          dimmed: anyHighlight && !litNodeIds.has(id),
          inflight: live ? (inflight.counts.get(id) ?? 0) : 0,
          watching: live && inflight.watching.has(id),
          ping: live ? (pings.get(id) ?? 0) : 0,
        } satisfies MapNodeData,
        draggable: false,
      })
    }
    const edges: Edge[] = []
    for (const e of graph.edges.values()) {
      if (!visible.has(e.from) || !visible.has(e.to)) continue
      const lit = live && inflight.edges.has(e.id)
      const watch = live && !lit && inflight.watchEdges.has(e.id)
      const pulse = watch && inflight.pulse.has(e.id)
      const onPath = litNodeIds.has(e.from) && litNodeIds.has(e.to)
      edges.push({
        id: e.id,
        source: e.from,
        target: e.to,
        type: 'mapEdge',
        data: { trips: live ? (tripsByEdge.get(e.id) ?? NO_TRIPS) : NO_TRIPS },
        className: `mapEdge prov-${e.provenance}${lit ? ' lit' : ''}${watch ? ' watch' : ''}${pulse ? ' pulse' : ''}${onPath ? ' sel' : ''}${anyHighlight && !onPath && !lit && !watch ? ' dim' : ''}`,
        label: lit && inflight.label && e.kind === 'handledBy' ? inflight.label : undefined,
        labelStyle: { fill: '#e2a640', fontFamily: "'Geist Mono Variable', ui-monospace, monospace", fontSize: 11 },
        labelBgStyle: { fill: '#0f1118' },
        style: edgeStyle(e, lit, watch),
        selectable: false,
        focusable: false,
      })
    }
    return { nodes, edges }
  }, [graph, visible, selectedNodeIds, litNodeIds, inflight, pings, model, tripsByEdge, live])

  // Fit the view when the set of visible nodes changes — always on the
  // first layout and when a column appears (the static map arriving),
  // otherwise only while the user has not panned/zoomed by hand.
  const visibleKey = useMemo(() => [...visible].sort().join('|'), [visible])
  const columnCount = useMemo(() => presentLayers(graph, visible, VIEW_LAYER_OF).length, [visible, graph])
  const fitted = useRef<{ key: string; columns: number } | null>(null)
  const userMoved = useRef(false)
  useEffect(() => {
    if (nodes.length === 0) return
    const prev = fitted.current
    if (prev && prev.key === visibleKey) return
    const columnsChanged = !prev || prev.columns !== columnCount
    fitted.current = { key: visibleKey, columns: columnCount }
    if (prev && userMoved.current && !columnsChanged) return
    const id = setTimeout(() => void rfRef.current.fitView({ padding: 0.15, duration: prev ? 250 : 0 }), 30)
    return () => clearTimeout(id)
  }, [nodes.length, visibleKey, columnCount])

  // The band grows and shrinks (collapse/maximize/splitter): keep the whole
  // graph in view until the user takes over the viewport. A change of width
  // alone is the inspector sliding in or out: the graph stays where it is
  // rather than jumping on every selection.
  useEffect(() => {
    const el = mapEl.current
    if (!el || typeof ResizeObserver === 'undefined') return
    let last = { w: el.clientWidth, h: el.clientHeight }
    let timer: ReturnType<typeof setTimeout> | null = null
    const observer = new ResizeObserver(() => {
      const next = { w: el.clientWidth, h: el.clientHeight }
      const heightChanged = next.h !== last.h
      last = next
      if (!heightChanged) return
      if (userMoved.current || next.w === 0 || next.h === 0) return
      if (timer) clearTimeout(timer)
      timer = setTimeout(() => void rfRef.current.fitView({ padding: 0.15, duration: 200 }), 60)
    })
    observer.observe(el)
    return () => {
      observer.disconnect()
      if (timer) clearTimeout(timer)
    }
  }, [])

  // Reveal on map.
  useEffect(() => {
    if (!mapFocus) return
    const n = rf.getNode(mapFocus.nodeId)
    if (!n) return
    void rf.setCenter(n.position.x + NODE_W / 2, n.position.y + NODE_H / 2, { zoom: 1.1, duration: 350 })
    if (mapFocus.select) select({ type: 'node', id: mapFocus.nodeId })
  }, [mapFocus, rf, select])

  const liveMeta = live
    ? [
        inflight.label ? `${inflight.label} in flight` : null,
        inflight.watches ? `${inflight.watches} ${inflight.watches === 1 ? 'watch' : 'watches'} live` : null,
      ]
        .filter(Boolean)
        .join(' · ')
    : `${full.nodes.size} nodes`

  return (
    <Band
      icon={<MapIcon />}
      title="Map"
      meta={liveMeta}
      collapsedMeta={liveMeta}
      actions={
        <>
          <div className="segmented" title="Columns">
            {COLUMN_KINDS.map((c) => {
              const on = c.kinds.every((k) => filters.nodeKinds.has(k))
              return (
                <button
                  key={c.label}
                  className={on ? 'on' : ''}
                  aria-pressed={on}
                  onClick={() => {
                    const next = new Set(filters.nodeKinds)
                    for (const k of c.kinds) on ? next.delete(k) : next.add(k)
                    setFilters({ nodeKinds: next })
                  }}
                >
                  {c.label}
                </button>
              )
            })}
          </div>
          {live && (
            <div className="segmented">
              {SHOW_MODES.map((m) => (
                <button key={m.id} className={filters.mapShow === m.id ? 'on' : ''} aria-pressed={filters.mapShow === m.id} title={m.title} onClick={() => setFilters({ mapShow: m.id })}>
                  {m.label}
                </button>
              ))}
            </div>
          )}
        </>
      }
      fixed={!live}
      layout={live ? layout : { ...layout, collapsed: false, maximized: true }}
      onToggle={() => toggleBand('map')}
      onMaximize={() => maximizeBand(layout.maximized ? null : 'map')}
    >
      <div className="map" ref={mapEl}>
        {full.nodes.size === 0 ? (
          <div className="empty">
            <h3>Nothing on the map yet</h3>
            <p>
              ViewModels, messages, and handlers appear as the app dispatches — or load the <code>chassis_map.json</code> written by
              chassis_builder for the full static architecture.
            </p>
          </div>
        ) : (
          <ReactFlow
            nodes={nodes}
            edges={edges}
            nodeTypes={nodeTypes}
            edgeTypes={edgeTypes}
            onNodeClick={(_, n) => {
              if (n.type === 'mapNode') select({ type: 'node', id: n.id })
            }}
            onPaneClick={() => select(null)}
            onMoveStart={(event) => {
              if (event) userMoved.current = true
            }}
            minZoom={0.2}
            maxZoom={2}
            proOptions={{ hideAttribution: true }}
            nodesConnectable={false}
            elementsSelectable
            panOnScroll
            zoomOnScroll={false}
            zoomOnPinch
            colorMode="dark"
          >
            <Background variant={BackgroundVariant.Dots} gap={22} size={1} color="#171a26" />
            <Controls showInteractive={false} position="bottom-right" />
          </ReactFlow>
        )}
        {full.nodes.size > 0 && visible.size === 0 && (
          <div className="mapEmptyHint mono">
            {filters.mapShow === 'active'
              ? `Nothing alive at ${formatClock(t)}`
              : filters.mapShow === 'used'
                ? `Nothing used yet at ${formatClock(t)}`
                : 'Every column is hidden'}
            {filters.mapShow !== 'all' ? ' — move the playhead, or show All' : ''}
          </div>
        )}
        {/* Provenance — what is declared, what was observed — is the overview's question. */}
        {!live && !full.hasStaticMap && full.nodes.size > 0 && !noticeDismissed && (
          <div className="mapNotice">
            <div className="mapNotice__text">
              <b>Observed only</b> — this session has no static map, so ViewModels and wiring appear as the app runs.
              Include the generated <code>chassisMap</code> in <code>TelemetryRecorder(staticMap: chassisMap)</code>,
              or load <code>chassis_map.json</code> here.
            </div>
            <button className="btn ghost small" onClick={() => mapFileInput.current?.click()}>
              Load chassis_map.json…
            </button>
            <button className="mapNotice__close" onClick={() => setNoticeDismissed(true)} aria-label="Dismiss">
              <X />
            </button>
            <input
              ref={mapFileInput}
              type="file"
              accept=".json,application/json"
              hidden
              onChange={(e) => {
                const file = e.target.files?.[0]
                e.target.value = ''
                if (file) void file.text().then(loadStaticMapText)
              }}
            />
          </div>
        )}
        {!live && (
          <div className="mapLegend mono">
            <div>
              <span className="mapLegend__line confirmed" /> observed
            </div>
            <div>
              <span className="mapLegend__line inferred" /> declared, not observed yet
            </div>
            {full.hasStaticMap && (
              <div>
                <span className="mapLegend__line runtime" /> observed, not declared
              </div>
            )}
          </div>
        )}
      </div>
    </Band>
  )
}

function edgeStyle(e: GraphEdge, lit: boolean, watch: boolean): React.CSSProperties {
  if (lit) return { stroke: '#e2a640', strokeWidth: 2 }
  if (watch) return { stroke: '#9d6ef2', strokeWidth: 1.6 }
  // A dependency comes from the static map only; the runtime cannot confirm
  // it, so "not observed" would mean nothing — drawn as a plain fact.
  if (e.kind === 'dependsOn' || e.kind === 'implementedBy') return { stroke: '#5d6685', strokeWidth: 1.2 }
  switch (e.provenance) {
    case 'inferred':
      return { stroke: '#3a4058', strokeWidth: 1, strokeDasharray: '4 4' }
    case 'confirmed':
      return { stroke: '#5d6685', strokeWidth: 1.2 }
    case 'runtime-only':
      return { stroke: '#7c82f2', strokeWidth: 1.4 }
  }
}
