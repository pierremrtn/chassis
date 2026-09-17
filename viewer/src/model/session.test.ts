import { readFileSync } from 'node:fs'
import { resolve } from 'node:path'
import { describe, expect, it } from 'vitest'

import { parseTrace } from '../trace/parse'
import { changedFields, diffValues } from './diff'
import { buildGraph, layoutGraph, vmNodeId, msgNodeId, handlerNodeId, LAYER_OF } from './graph'
import { describeEvent, payloadOf } from './describe'
import { aliveEvents, applyEvents, buildSession, createSession, previousState, tracksOf } from './session'

const fixturePath = resolve(__dirname, '../../../chassis_telemetry/test/fixtures/sample.chassis-trace.json')
const parsed = parseTrace(readFileSync(fixturePath, 'utf8'))

describe('session model', () => {
  const model = buildSession(parsed.session, parsed.events)

  it('groups events into flows by dispatchId', () => {
    expect(model.events).toHaveLength(parsed.events.length)
    const flows = [...model.flows.values()]
    expect(flows.length).toBeGreaterThan(10)
    const logMeal = flows.filter((f) => f.messageType === 'LogMealCommand')
    expect(logMeal).toHaveLength(2)
    const [first, dropped] = logMeal
    expect(first!.status).toBe('done')
    expect(first!.handler).toBe('LogMealHandler')
    expect(first!.durationUs).toBeGreaterThan(0)
    expect(dropped!.status).toBe('dropped')
    expect(dropped!.winnerDispatchId).toBe(first!.id)
  })

  it('builds one track per ViewModel instance with stats', () => {
    const tracks = tracksOf(model)
    expect(tracks.map((t) => t.vm.type)).toEqual(['JournalViewModel', 'WeightViewModel', 'FoodSearchViewModel'])
    const journal = tracks[0]!
    expect(journal.createdAt).toBeDefined()
    expect(journal.disposedAt).toBeDefined()
    expect(journal.stats.dispatches).toBeGreaterThan(0)
    expect(journal.stats.errors).toBe(2) // summary timeout + double delete
    expect(journal.stats.watches).toBe(1)
    expect(journal.states.length).toBeGreaterThan(2)
    const search = tracks[2]!
    expect(search.stats.debounced).toBe(5)
    expect(search.stats.superseded).toBe(1)
  })

  it('marks watch flows with their end reason', () => {
    const watches = [...model.flows.values()].filter((f) => f.kind === 'watch')
    expect(watches).toHaveLength(2)
    for (const w of watches) {
      expect(w.status).toBe('ended')
      expect(w.endReason).toBe('disposed')
      expect(w.emissions.length).toBeGreaterThan(0)
    }
  })

  it('collects errors and reconstructs previous states', () => {
    // Two failed results, then the two uncaught errors — no ViewModel, no flow.
    expect(model.errors.map((e) => e.seq)).toEqual([70, 82, 89, 90])
    const uncaught = model.errors.filter((e) => e.kind === 'uncaughtError')
    expect(uncaught.map((e) => (e.kind === 'uncaughtError' ? e.source : ''))).toEqual(['framework', 'isolate'])
    expect(uncaught.every((e) => !('vm' in e) && !('dispatchId' in e))).toBe(true)
    const change = model.events.find((e) => e.kind === 'stateChanged')!
    const prev = previousState(model, change)
    expect(prev).toBeDefined()
    expect(prev!.seq).toBeLessThan(change.seq)
  })

  it('describes an uncaught error like the query layer: type, then message · context', () => {
    const event = model.events.find((e) => e.kind === 'uncaughtError')!
    const d = describeEvent(model, event)
    expect(d.kindClass).toBe('k-error')
    expect(d.isError).toBe(true)
    expect(d.subject).toBe('FlutterError')
    expect(d.detail).toBe('A JournalViewModel was used after being disposed. · building JournalScreen(dirty)')
    expect(d.owner).toBe('')
    expect(d.flowId).toBeNull()
    const payload = payloadOf(event)!
    expect(payload.label).toBe('FlutterError')
    expect(Object.keys(payload.value as object)).toEqual(['$type', 'source', 'fatal', 'library', 'context', 'error', 'stackTrace'])
  })

  it('applies live batches incrementally and ignores duplicates', () => {
    const live = createSession(parsed.session)
    const half = Math.floor(parsed.events.length / 2)
    expect(applyEvents(live, parsed.events.slice(0, half))).toBe(half)
    const v1 = live.version
    expect(applyEvents(live, parsed.events.slice(0, half))).toBe(0)
    expect(live.version).toBe(v1)
    expect(applyEvents(live, parsed.events.slice(half))).toBe(parsed.events.length - half)
    expect(live.flows.size).toBe(model.flows.size)
    expect([...live.tracks.keys()]).toEqual([...model.tracks.keys()])
    expect(live.errors.length).toBe(model.errors.length)
  })
})

describe('graph', () => {
  const model = buildSession(parsed.session, parsed.events)

  it('derives ViewModels, messages, and handlers from the session', () => {
    const graph = buildGraph(model, null)
    expect(graph.nodes.get(vmNodeId('JournalViewModel'))?.kind).toBe('viewModel')
    expect(graph.nodes.get(msgNodeId('LogMealCommand'))?.kind).toBe('command')
    expect(graph.nodes.get(msgNodeId('GetDailySummaryQuery'))?.kind).toBe('readQuery')
    expect(graph.nodes.get(msgNodeId('WatchDailyJournalQuery'))?.kind).toBe('watchQuery')
    expect(graph.nodes.get(handlerNodeId('LogMealHandler'))?.kind).toBe('handler')
    const dispatch = graph.edges.get(`${vmNodeId('JournalViewModel')}→${msgNodeId('LogMealCommand')}`)
    expect(dispatch?.provenance).toBe('confirmed')
    const handled = graph.edges.get(`${msgNodeId('LogMealCommand')}→${handlerNodeId('LogMealHandler')}`)
    expect(handled?.provenance).toBe('confirmed')
    expect(graph.stats.get(msgNodeId('LogMealCommand'))?.dispatches).toBe(2)
    expect(graph.hasStaticMap).toBe(false)
  })

  it('merges a static map with provenance', () => {
    const graph = buildGraph(model, {
      format: 'chassis-map',
      version: 1,
      nodes: [
        { id: 'vm:JournalViewModel', kind: 'viewModel', name: 'JournalViewModel', feature: 'journal' },
        { id: 'msg:LogMealCommand', kind: 'command', name: 'LogMealCommand', feature: 'journal' },
        { id: 'msg:ArchiveDayCommand', kind: 'command', name: 'ArchiveDayCommand', feature: 'journal' },
        { id: 'handler:LogMealHandler', kind: 'handler', name: 'LogMealHandler' },
        { id: 'port:IJournalRepository', kind: 'port', name: 'IJournalRepository' },
      ],
      edges: [
        { from: 'vm:JournalViewModel', to: 'msg:LogMealCommand', kind: 'dispatches' },
        { from: 'vm:JournalViewModel', to: 'msg:ArchiveDayCommand', kind: 'dispatches' },
        { from: 'handler:LogMealHandler', to: 'port:IJournalRepository', kind: 'dependsOn' },
      ],
    })
    expect(graph.edges.get('vm:JournalViewModel→msg:LogMealCommand')?.provenance).toBe('confirmed')
    expect(graph.edges.get('vm:JournalViewModel→msg:ArchiveDayCommand')?.provenance).toBe('inferred')
    expect(graph.edges.get('vm:JournalViewModel→msg:DeleteMealCommand')?.provenance).toBe('runtime-only')
    expect(graph.edges.get('handler:LogMealHandler→port:IJournalRepository')?.provenance).toBe('inferred')
    expect(graph.features).toEqual(['journal'])
    expect(graph.nodes.get('msg:ArchiveDayCommand')?.runtime).toBe(false)
  })

  it('lays nodes out in columns', () => {
    const graph = buildGraph(model, null)
    const layout = layoutGraph(graph, new Set(graph.nodes.keys()))
    for (const [id, pos] of layout) {
      expect(pos.layer).toBe(LAYER_OF[graph.nodes.get(id)!.kind])
    }
    const vms = [...layout.values()].filter((n) => n.layer === 0)
    const ys = vms.map((n) => n.y).sort((a, b) => a - b)
    for (let i = 1; i < ys.length; i++) expect(ys[i]).toBeGreaterThan(ys[i - 1]!)
  })

  it('keeps the order of placed nodes as the graph grows (ranks)', () => {
    // Replay the session in two halves: the second half adds nodes and
    // edges; nodes placed by the first half must not move relative to each
    // other, and newcomers land in their column.
    // (No handler registry, so messages and handlers only appear as
    // observed — the second half really adds nodes.)
    const half = Math.floor(parsed.events.length / 4)
    const early = buildSession({ ...parsed.session, handlers: [] }, parsed.events.slice(0, half))
    const ranks = new Map<string, number>()
    const g1 = buildGraph(early, null)
    const l1 = layoutGraph(g1, new Set(g1.nodes.keys()), undefined, ranks)
    applyEvents(early, parsed.events.slice(half))
    const g2 = buildGraph(early, null)
    const l2 = layoutGraph(g2, new Set(g2.nodes.keys()), undefined, ranks)
    expect(g2.nodes.size).toBeGreaterThan(g1.nodes.size)
    const columnOrder = (layout: Map<string, { layer: number; y: number }>, ids: Iterable<string>) => {
      const byLayer = new Map<number, string[]>()
      for (const id of ids) {
        const n = layout.get(id)!
        const arr = byLayer.get(n.layer) ?? []
        arr.push(id)
        byLayer.set(n.layer, arr)
      }
      for (const arr of byLayer.values()) arr.sort((a, b) => layout.get(a)!.y - layout.get(b)!.y)
      return byLayer
    }
    const before = columnOrder(l1, l1.keys())
    const after = columnOrder(l2, l1.keys()) // the old nodes only, in the new layout
    for (const [layer, ids] of before) expect(after.get(layer)).toEqual(ids)
    // Same inputs again → identical layout (the ranks are stable).
    const l3 = layoutGraph(g2, new Set(g2.nodes.keys()), undefined, ranks)
    expect([...l3.entries()]).toEqual([...l2.entries()])
  })
})

describe('diff', () => {
  it('finds changed, added, and removed paths', () => {
    const before = { $type: 'S', a: 1, b: { $type: 'T', c: 'x', d: [1, 2] }, gone: true }
    const after = { $type: 'S', a: 2, b: { $type: 'T', c: 'x', d: [1, 3, 4] }, fresh: null }
    const diff = diffValues(before, after)
    expect([...diff.changes.entries()].sort()).toEqual(
      [
        ['a', 'changed'],
        ['b.d.1', 'changed'],
        ['b.d.2', 'added'],
        ['fresh', 'added'],
        ['gone', 'removed'],
      ].sort(),
    )
    expect(diff.touched.has('b')).toBe(true)
    expect(diff.touched.has('b.d')).toBe(true)
    expect(changedFields(diff).sort()).toEqual(['a', 'b', 'fresh', 'gone'])
  })

  it('treats leaves by type and repr', () => {
    expect(diffValues({ $type: 'Color', $repr: 'red' }, { $type: 'Color', $repr: 'red' }).changes.size).toBe(0)
    expect(diffValues({ $type: 'Color', $repr: 'red' }, { $type: 'Color', $repr: 'blue' }).changes.size).toBe(1)
    expect(diffValues(1, '1').changes.get('')).toBe('changed')
  })
})

describe('aliveEvents', () => {
  // A view restarting mid-session: everything alive at the cut must survive
  // it, and what follows must still attach to its flows.
  const cut = Math.floor(parsed.events.length / 2)
  const before = buildSession(parsed.session, parsed.events.slice(0, cut))
  const alive = aliveEvents(before)
  const restarted = buildSession(parsed.session, alive)

  it('re-times real events to t = 0, in seq order', () => {
    expect(alive.length).toBeGreaterThan(0)
    expect(alive.every((e) => e.t === 0)).toBe(true)
    expect(alive.map((e) => e.seq)).toEqual([...alive.map((e) => e.seq)].sort((a, b) => a - b))
    const seqs = new Set(parsed.events.map((e) => e.seq))
    expect(alive.every((e) => seqs.has(e.seq))).toBe(true)
  })

  it('keeps the live instances with their last state, and drops the disposed ones', () => {
    const living = tracksOf(before).filter((t) => t.disposedAt === undefined)
    expect(living.length).toBeGreaterThan(0)
    expect(tracksOf(restarted).map((t) => t.key).sort()).toEqual(living.map((t) => t.key).sort())
    for (const track of living) {
      const restartedTrack = restarted.tracks.get(track.key)!
      expect(restartedTrack.states.at(-1)?.value).toEqual(track.states.at(-1)?.value)
      expect(restartedTrack.createdAt).toBe(0)
    }
  })

  it('keeps the open flows, so the events after the cut still attach', () => {
    const open = [...before.flows.values()].filter((f) => f.status === 'active' || f.status === 'inflight' || f.status === 'requested')
    expect(open.length).toBeGreaterThan(0)
    expect([...restarted.flows.keys()].sort()).toEqual(open.map((f) => f.id).sort())
    const rest = parsed.events.slice(cut)
    applyEvents(restarted, rest)
    for (const e of rest) {
      if ('dispatchId' in e && e.dispatchId !== undefined && open.some((f) => f.id === e.dispatchId)) {
        expect(restarted.flows.get(e.dispatchId)!.events).toContain(e)
      }
    }
  })
})
