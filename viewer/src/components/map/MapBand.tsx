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
import { Filter, Map as MapIcon, Search, X } from 'lucide-react'
import { useEffect, useMemo, useRef, useState } from 'react'

import {
  buildGraph,
  downstreamOf,
  LAYER_OF,
  LAYER_TITLES,
  layoutGraph,
  NODE_H,
  NODE_W,
  reachableFrom,
  vmNodeId,
  msgNodeId,
  handlerNodeId,
  type Graph,
  type GraphEdge,
  type GraphNode,
  type NodeKind,
  type Provenance,
} from '../../model/graph'
import { tracksOf } from '../../model/session'
import { useStore, ALL_NODE_KINDS, type MapScope } from '../../store/store'
import { Band } from '../bands/Band'
import './map.css'

const KIND_LABEL: Record<NodeKind, string> = {
  viewModel: 'ViewModels',
  command: 'Commands',
  readQuery: 'ReadQueries',
  watchQuery: 'WatchQueries',
  handler: 'Handlers',
  port: 'Ports',
  implementation: 'Implementations',
}

type MapNodeData = {
  node: GraphNode
  selected: boolean
  dimmed: boolean
  inflight: number
  pinned: boolean
  matched: boolean
  /**
   * ViewModels: the seq of the latest state change since the session was
   * opened (0 = none). A new value re-keys the ping element, which restarts
   * its one-shot animation.
   */
  ping: number
}

function MapNodeView({ data }: NodeProps<Node<MapNodeData>>) {
  const { node, selected, dimmed, inflight, pinned, matched, ping } = data
  return (
    <div
      className={`mapNode k-${node.kind}${selected ? ' selected' : ''}${dimmed ? ' dimmed' : ''}${inflight ? ' inflight' : ''}${pinned ? ' pinned' : ''}${matched ? ' matched' : ''}${node.runtime ? '' : ' static-only'}`}
      style={{ width: NODE_W, height: NODE_H }}
      title={`${node.name}${node.feature ? ` · ${node.feature}` : ''}${node.runtime ? '' : ' · not observed in this session'}`}
    >
      <Handle type="target" position={Position.Left} className="mapNode__handle" />
      <span className="mapNode__bar" />
      <span className="mapNode__name mono">{node.name}</span>
      {inflight > 0 && <span className="mapNode__halo" />}
      {ping > 0 && <span key={ping} className="mapNode__ping" />}
      <Handle type="source" position={Position.Right} className="mapNode__handle" />
    </div>
  )
}

function LayerTitleView({ data }: NodeProps<Node<{ title: string; count: number }>>) {
  return (
    <div className="mapLayerTitle">
      {data.title} <span>{data.count}</span>
    </div>
  )
}

const nodeTypes = { mapNode: MapNodeView, layerTitle: LayerTitleView }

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
  const toggleNodeKind = useStore((s) => s.toggleNodeKind)
  const toggleFeature = useStore((s) => s.toggleFeature)
  const toggleProvenance = useStore((s) => s.toggleProvenance)
  const togglePinned = useStore((s) => s.togglePinned)
  const resetFilters = useStore((s) => s.resetFilters)
  const hoveredFlow = useStore((s) => s.hoveredFlow)
  const mapFocus = useStore((s) => s.mapFocus)
  const appConnected = useStore((s) => s.appConnected)
  const recording = useStore((s) => s.recording)
  const source = useStore((s) => s.source)
  const loadStaticMapText = useStore((s) => s.loadStaticMapText)
  const [filtersOpen, setFiltersOpen] = useState(false)
  const [nodeSearch, setNodeSearch] = useState('')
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

  const graph: Graph = useMemo(() => buildGraph(model, staticMap), [model, version, staticMap])
  const live = source?.kind === 'live' && appConnected && recording

  // Selection-derived highlight: the node, its flow's nodes, or the VM.
  const selectedNodeIds = useMemo(() => {
    const ids = new Set<string>()
    if (!selection) return ids
    if (selection.type === 'node') ids.add(selection.id)
    else if (selection.type === 'vm') {
      const track = model.tracks.get(selection.key)
      if (track) ids.add(vmNodeId(track.vm.type))
    } else {
      const flow =
        selection.type === 'flow'
          ? model.flows.get(selection.id)
          : (() => {
              const ev = model.events.find((e) => e.seq === selection.seq)
              if (!ev) return undefined
              if ('dispatchId' in ev && ev.dispatchId !== undefined) return model.flows.get(ev.dispatchId)
              if ('vm' in ev && ev.vm) ids.add(vmNodeId(ev.vm.type))
              return undefined
            })()
      if (flow) {
        ids.add(vmNodeId(flow.vm.type))
        ids.add(msgNodeId(flow.messageType))
        if (flow.handler) ids.add(handlerNodeId(flow.handler))
      }
    }
    return ids
  }, [selection, model, version])

  // In-flight flows light their path up (live), hovered flow too.
  const inflight = useMemo(() => {
    const counts = new Map<string, number>()
    const edges = new Set<string>()
    const mark = (f: { vm: { type: string }; messageType: string; handler?: string; id: number }, label: boolean) => {
      const v = vmNodeId(f.vm.type)
      const m = msgNodeId(f.messageType)
      counts.set(m, (counts.get(m) ?? 0) + 1)
      edges.add(`${v}→${m}`)
      if (f.handler) {
        const h = handlerNodeId(f.handler)
        counts.set(h, (counts.get(h) ?? 0) + 1)
        edges.add(`${m}→${h}`)
      }
      void label
    }
    let label: string | null = null
    if (live) {
      for (const f of model.flows.values()) {
        if (f.status === 'inflight' || (f.kind === 'watch' && f.status === 'active')) {
          if (f.status === 'inflight') {
            mark(f, true)
            label = `#${f.id}`
          }
        }
      }
    }
    if (hoveredFlow !== null) {
      const f = model.flows.get(hoveredFlow)
      if (f) mark(f, false)
    }
    return { counts, edges, label }
  }, [model, version, live, hoveredFlow])

  // Visible nodes per filters.
  const { visible, scopeLabel } = useMemo(() => {
    const all = new Set<string>()
    for (const n of graph.nodes.values()) {
      if (!filters.nodeKinds.has(n.kind)) continue
      if (filters.features.size && n.feature && !filters.features.has(n.feature)) continue
      if (filters.features.size && !n.feature && graph.hasStaticMap) continue
      all.add(n.id)
    }
    let scoped = all
    let label = graph.hasStaticMap ? 'whole app' : 'observed'
    if (filters.mapScope === 'reachable' && selectedNodeIds.size) {
      const reach = new Set<string>()
      for (const id of selectedNodeIds) {
        const n = graph.nodes.get(id)
        const set = n?.kind === 'viewModel' ? downstreamOf(graph, id) : reachableFrom(graph, id)
        for (const x of set) reach.add(x)
      }
      scoped = new Set([...all].filter((id) => reach.has(id)))
      const first = [...selectedNodeIds][0]
      label = `reachable from ${graph.nodes.get(first!)?.name ?? 'selection'}`
    } else if (filters.mapScope === 'picked' && filters.pinned.size) {
      scoped = new Set([...all].filter((id) => filters.pinned.has(id)))
      label = `${filters.pinned.size} picked`
    }
    for (const id of filters.pinned) if (graph.nodes.has(id)) scoped.add(id)
    if (filters.features.size) label = [...filters.features].join(', ') + ' scope'
    return { visible: scoped, scopeLabel: label }
  }, [graph, filters.nodeKinds, filters.features, filters.mapScope, filters.pinned, selectedNodeIds])

  const search = filters.search.trim().toLowerCase()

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
    tracksOf(model).forEach((t, i) => {
      if (!order.has(vmNodeId(t.vm.type))) order.set(vmNodeId(t.vm.type), i)
    })
    const pos = layoutGraph(graph, visible, order, ranks.current!.map)
    const counts = [0, 0, 0, 0, 0]
    for (const id of visible) counts[LAYER_OF[graph.nodes.get(id)!.kind]]!++
    const nodes: Node[] = []
    LAYER_TITLES.forEach((title, layer) => {
      if (layer > 2 && counts[layer] === 0) return
      nodes.push({
        id: `layer:${layer}`,
        type: 'layerTitle',
        position: { x: layer * (NODE_W + 120), y: -44 },
        data: { title: title.toUpperCase(), count: counts[layer]! },
        selectable: false,
        draggable: false,
      })
    })
    const anyHighlight = selectedNodeIds.size > 0 || search.length > 0
    for (const [id, p] of pos) {
      const gn = graph.nodes.get(id)!
      const matched = search.length > 0 && gn.name.toLowerCase().includes(search)
      const inSel = selectedNodeIds.has(id)
      nodes.push({
        id,
        type: 'mapNode',
        position: { x: p.x, y: p.y },
        data: {
          node: gn,
          selected: inSel,
          dimmed: anyHighlight && !inSel && !matched && (search.length > 0 || selectedNodeIds.size > 0 ? !neighborsSelected(graph, id, selectedNodeIds) : false),
          inflight: inflight.counts.get(id) ?? 0,
          pinned: filters.pinned.has(id),
          matched,
          ping: pings.get(id) ?? 0,
        } satisfies MapNodeData,
        draggable: false,
      })
    }
    const edges: Edge[] = []
    for (const e of graph.edges.values()) {
      if (!visible.has(e.from) || !visible.has(e.to)) continue
      if (!filters.provenance.has(e.provenance)) continue
      const lit = inflight.edges.has(e.id)
      const touchesSel = selectedNodeIds.has(e.from) || selectedNodeIds.has(e.to)
      edges.push({
        id: e.id,
        source: e.from,
        target: e.to,
        type: 'default',
        className: `mapEdge prov-${e.provenance}${lit ? ' lit' : ''}${touchesSel ? ' sel' : ''}${anyHighlight && !touchesSel && !lit ? ' dim' : ''}`,
        label: lit && inflight.label && e.kind === 'handledBy' ? inflight.label : undefined,
        labelStyle: { fill: '#e2a640', fontFamily: "'Geist Mono Variable', ui-monospace, monospace", fontSize: 11 },
        labelBgStyle: { fill: '#0f1118' },
        style: edgeStyle(e, lit),
        selectable: false,
        focusable: false,
      })
    }
    return { nodes, edges }
  }, [graph, visible, selectedNodeIds, inflight, pings, filters.pinned, filters.provenance, search, model])

  // Fit the view when the set of visible nodes changes — always on the
  // first layout and when a column appears (the static map arriving),
  // otherwise only while the user has not panned/zoomed by hand.
  const visibleKey = useMemo(() => [...visible].sort().join('|'), [visible])
  const columnCount = useMemo(() => new Set([...visible].map((id) => LAYER_OF[graph.nodes.get(id)!.kind])).size, [visible, graph])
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
  // graph in view until the user takes over the viewport.
  useEffect(() => {
    const el = mapEl.current
    if (!el || typeof ResizeObserver === 'undefined') return
    let last = { w: el.clientWidth, h: el.clientHeight }
    let timer: ReturnType<typeof setTimeout> | null = null
    const observer = new ResizeObserver(() => {
      const next = { w: el.clientWidth, h: el.clientHeight }
      if (next.w === last.w && next.h === last.h) return
      last = next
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
    select({ type: 'node', id: mapFocus.nodeId })
  }, [mapFocus, rf, select])

  const inflightCount = [...inflight.counts.values()].length
  const activeFilters =
    (filters.nodeKinds.size !== ALL_NODE_KINDS.length ? 1 : 0) +
    (filters.features.size ? 1 : 0) +
    (filters.mapScope !== 'all' ? 1 : 0) +
    (filters.provenance.size !== 3 ? 1 : 0) +
    (filters.pinned.size ? 1 : 0)
  const totalNodes = graph.nodes.size
  const edgeCount = edges.length
  const searchHits = nodeSearch ? [...graph.nodes.values()].filter((n) => n.name.toLowerCase().includes(nodeSearch.toLowerCase())).slice(0, 12) : []

  return (
    <Band
      icon={<MapIcon />}
      title="Map"
      meta={
        <>
          {scopeLabel}
          {live && inflight.label ? ` · ${inflight.label} in flight` : ''}
          {!live && inflightCount === 0 ? ` · ${visible.size} nodes` : ''}
        </>
      }
      collapsedMeta={`${visible.size} of ${totalNodes} nodes · ${scopeLabel}${live && inflight.label ? ` · ${inflight.label} in flight` : ''}`}
      actions={
        <>
          <span className="pill">
            <b>{visible.size}</b> of {totalNodes} nodes · {edgeCount} edges
          </span>
          <button
            className={`pill${filters.provenance.size !== 3 ? ' on' : ''}`}
            onClick={() => setFilters({ provenance: new Set<Provenance>(filters.provenance.size === 3 ? ['confirmed', 'runtime-only'] : ['inferred', 'confirmed', 'runtime-only']) })}
            title="Toggle inferred edges"
          >
            Edges <b>{filters.provenance.size === 3 ? 'all' : 'observed'}</b>
          </button>
          <button className={`pill${activeFilters ? ' on' : ''}`} onClick={() => setFiltersOpen(!filtersOpen)}>
            <Filter /> Filters <b>{activeFilters ? `${activeFilters} active` : 'none'}</b>
          </button>
        </>
      }
      layout={layout}
      onToggle={() => toggleBand('map')}
      onMaximize={() => maximizeBand(layout.maximized ? null : 'map')}
    >
      <div className="map" ref={mapEl}>
        {graph.nodes.size === 0 ? (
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
            onNodeClick={(_, n) => {
              if (n.type === 'mapNode') select({ type: 'node', id: n.id })
            }}
            onPaneClick={() => {
              if (selection?.type === 'node') select(null)
            }}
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
        {!graph.hasStaticMap && graph.nodes.size > 0 && !noticeDismissed && (
          <div className="mapNotice">
            <div className="mapNotice__text">
              <b>Observed only</b> — no static map is served, so ViewModels and wiring appear as the app runs. Start the viewer
              from the app directory (it serves <code>chassis_map.json</code>), pass <code>--map</code>, or load the file here.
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
        <div className="mapLegend mono">
          <div>
            <span className="mapLegend__line inferred" /> inferred
          </div>
          <div>
            <span className="mapLegend__line confirmed" /> confirmed
          </div>
          <div>
            <span className="mapLegend__line runtime" /> runtime-only
          </div>
        </div>
        {filtersOpen && (
          <div className="mapFilters">
            <label className="search mapFilters__search">
              <Search />
              <input
                placeholder="Find a node to pin…"
                value={nodeSearch}
                onChange={(e) => setNodeSearch(e.target.value)}
                spellCheck={false}
              />
              {nodeSearch && <span className="muted mono">{searchHits.length} hits</span>}
            </label>
            {searchHits.length > 0 && (
              <ul className="mapFilters__hits">
                {searchHits.map((n) => (
                  <li key={n.id}>
                    <label>
                      <input type="checkbox" checked={filters.pinned.has(n.id)} onChange={() => togglePinned(n.id)} />
                      <span className={`swatch k-${n.kind}`} />
                      <span className="mono">{n.name}</span>
                      <span className="muted mapFilters__kind">{KIND_LABEL[n.kind].replace(/s$/, '')}</span>
                    </label>
                  </li>
                ))}
              </ul>
            )}
            {filters.pinned.size > 0 && (
              <div className="mapFilters__pins">
                {[...filters.pinned].map((id) => (
                  <button key={id} className="chip on" onClick={() => togglePinned(id)}>
                    {graph.nodes.get(id)?.name ?? id} <X />
                  </button>
                ))}
                <span className="muted">{filters.pinned.size} pinned to the view</span>
              </div>
            )}

            <div className="sectionTitle">Scenario</div>
            <div className="mapFilters__scen">
              {(
                [
                  ['all', 'Everything', graph.nodes.size],
                  ['reachable', 'Reachable from selection', selectedNodeIds.size ? '' : 'select a node'],
                  ['picked', 'Only picked nodes', filters.pinned.size],
                ] as [MapScope, string, string | number][]
              ).map(([scope, label, count]) => (
                <button key={scope} className={filters.mapScope === scope ? 'on' : ''} onClick={() => setFilters({ mapScope: scope })}>
                  <span className="dotc" /> {label}
                  <span className="muted mono">{count}</span>
                </button>
              ))}
            </div>

            <div className="sectionTitle">
              Node types
              <span className="mapFilters__links">
                <button onClick={() => setFilters({ nodeKinds: new Set(ALL_NODE_KINDS) })}>all</button> ·{' '}
                <button onClick={() => setFilters({ nodeKinds: new Set() })}>none</button>
              </span>
            </div>
            <ul className="mapFilters__kinds">
              {ALL_NODE_KINDS.map((kind) => {
                const total = [...graph.nodes.values()].filter((n) => n.kind === kind).length
                const shown = [...visible].filter((id) => graph.nodes.get(id)!.kind === kind).length
                return (
                  <li key={kind}>
                    <label>
                      <input type="checkbox" checked={filters.nodeKinds.has(kind)} onChange={() => toggleNodeKind(kind)} />
                      <span className={`swatch k-${kind}`} />
                      {KIND_LABEL[kind]}
                      <span className="muted mono mapFilters__count">
                        {shown}/{total}
                      </span>
                    </label>
                  </li>
                )
              })}
            </ul>

            {graph.features.length > 0 && (
              <>
                <div className="sectionTitle">Feature</div>
                <div className="mapFilters__chips">
                  {graph.features.map((f) => (
                    <button key={f} className={`chip${filters.features.has(f) ? ' on' : ''}`} onClick={() => toggleFeature(f)}>
                      {f}
                    </button>
                  ))}
                </div>
              </>
            )}

            <div className="sectionTitle">Edge provenance</div>
            <ul className="mapFilters__kinds">
              {(['inferred', 'confirmed', 'runtime-only'] as Provenance[]).map((p) => {
                const n = [...graph.edges.values()].filter((e) => e.provenance === p).length
                return (
                  <li key={p}>
                    <label>
                      <input type="checkbox" checked={filters.provenance.has(p)} onChange={() => toggleProvenance(p)} />
                      <span className={`mapLegend__line ${p === 'runtime-only' ? 'runtime' : p}`} />
                      {p}
                      <span className="muted mono mapFilters__count">{n}</span>
                    </label>
                  </li>
                )
              })}
            </ul>

            <div className="mapFilters__foot">
              <button className="btn ghost small" onClick={resetFilters}>
                Reset
              </button>
              <button className="btn small" onClick={() => setFiltersOpen(false)}>
                Done
              </button>
            </div>
          </div>
        )}
      </div>
    </Band>
  )
}

function neighborsSelected(graph: Graph, id: string, selected: Set<string>): boolean {
  for (const e of graph.edges.values()) {
    if ((e.from === id && selected.has(e.to)) || (e.to === id && selected.has(e.from))) return true
  }
  return false
}

function edgeStyle(e: GraphEdge, lit: boolean): React.CSSProperties {
  if (lit) return { stroke: '#e2a640', strokeWidth: 2 }
  switch (e.provenance) {
    case 'inferred':
      return { stroke: '#3a4058', strokeWidth: 1, strokeDasharray: '4 4' }
    case 'confirmed':
      return { stroke: '#5d6685', strokeWidth: 1.2 }
    case 'runtime-only':
      return { stroke: '#7c82f2', strokeWidth: 1.4 }
  }
}
