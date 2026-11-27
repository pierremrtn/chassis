import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

import { useStore } from './store'
import { buildGraph, staticMapFor } from '../model/graph'
import { encodeTraceDocument } from '../trace/parse'

const bands = () => useStore.getState().bands
const collapsedOf = () => ({ map: bands().map.collapsed, events: bands().events.collapsed, timeline: bands().timeline.collapsed })
const maximizedOf = () => ({ map: bands().map.maximized, events: bands().events.maximized, timeline: bands().timeline.maximized })
const none = { map: false, events: false, timeline: false }

describe('session maps', () => {
  const map = (name: string) => ({
    format: 'chassis-map', version: 1,
    nodes: [{ id: `vm:${name}`, name, kind: 'viewModel' }], edges: [],
  })
  const trace = (name: string) => ({
    format: 'chassis-trace', version: 1,
    session: { id: name, startedAt: '2026-09-17T12:00:00Z', handlers: [], staticMap: map(name) },
    events: [],
  })
  beforeEach(() => {
    vi.stubGlobal('location', { pathname: '/session/local' })
    useStore.setState({ error: null, model: null, staticMap: null })
  })
  afterEach(() => vi.unstubAllGlobals())

  it('opens traces with embedded maps as sessions and switches their maps', () => {
    for (const name of ['First', 'Second']) {
      useStore.getState().openLocalText(`${name}.json`, JSON.stringify(trace(name)))
      const { model, staticMap, error } = useStore.getState()
      expect(error).toBeNull()
      expect(model?.session.id).toBe(name)
      const graph = buildGraph(model, staticMapFor(model, staticMap))
      expect([...graph.nodes.keys()]).toEqual([`vm:${name}`])
      expect(JSON.parse(encodeTraceDocument(model!.session, [])).session.staticMap).toEqual(map(name))
    }
  })

  it('reads a map from NDJSON and keeps a manual override with only that session', () => {
    const document = trace('First')
    useStore.getState().openLocalText('first.ndjson', JSON.stringify({ ...document, events: undefined }) + '\n' +
      JSON.stringify({ seq: 1, t: 0, kind: 'custom', name: 'ready', data: {} }))
    expect(useStore.getState().error).toBeNull()
    useStore.getState().loadStaticMapText(JSON.stringify(map('Override')))
    expect(useStore.getState().model?.session.staticMap).toMatchObject(map('Override'))
    useStore.getState().openLocalText('second.json', JSON.stringify(trace('Second')))
    expect(useStore.getState().model?.session.staticMap).toEqual(map('Second'))
    expect(useStore.getState().staticMap).toBeNull()
  })

  it('opens runtime events even if the embedded map uses a newer version', () => {
    const document = trace('Future')
    document.session.staticMap.version = 99
    useStore.getState().openLocalText('future.json', JSON.stringify(document))
    const { model, staticMap, error } = useStore.getState()
    expect(error).toBeNull()
    expect(buildGraph(model, staticMapFor(model, staticMap)).hasStaticMap).toBe(false)
  })
})

describe('band layout', () => {
  beforeEach(() => {
    useStore.setState({
      bands: {
        map: { collapsed: false, weight: 0.26, maximized: false },
        events: { collapsed: false, weight: 0.4, maximized: false },
        timeline: { collapsed: false, weight: 0.34, maximized: false },
      },
      bandsBeforeMaximize: null,
    })
  })

  it('maximize folds the others; restore brings back the layout it hid', () => {
    const { toggleBand, maximizeBand } = useStore.getState()
    toggleBand('map')
    maximizeBand('timeline')
    expect(collapsedOf()).toEqual({ map: true, events: true, timeline: false })
    expect(maximizedOf()).toEqual({ ...none, timeline: true })

    maximizeBand(null)
    // The map was folded by the user, not by maximize: it stays so.
    expect(collapsedOf()).toEqual({ map: true, events: false, timeline: false })
    expect(maximizedOf()).toEqual(none)
  })

  it('maximizing another band in a row restores the first layout', () => {
    const { maximizeBand } = useStore.getState()
    maximizeBand('timeline')
    maximizeBand('events')
    expect(collapsedOf()).toEqual({ map: true, events: false, timeline: true })
    maximizeBand(null)
    expect(collapsedOf()).toEqual(none)
  })

  it('expanding a band next to a maximized one ends the maximized layout', () => {
    const { toggleBand, maximizeBand } = useStore.getState()
    maximizeBand('timeline')
    toggleBand('events')
    // Both on screen, both weighted: neither keeps a maximized flex-grow.
    expect(collapsedOf()).toEqual({ map: true, events: false, timeline: false })
    expect(maximizedOf()).toEqual(none)
    expect(bands().events.weight).toBe(0.4)
    expect(bands().timeline.weight).toBe(0.34)
    expect(useStore.getState().bandsBeforeMaximize).toBeNull()
  })

  it('focusing a map node while a band is maximized expands the map and ends the maximized layout', () => {
    const { maximizeBand, focusMapNode } = useStore.getState()
    maximizeBand('events')
    focusMapNode('vm:X')
    expect(collapsedOf()).toEqual({ map: false, events: false, timeline: true })
    expect(maximizedOf()).toEqual(none)
  })

  it('folding the maximized band leaves nothing maximized', () => {
    const { toggleBand, maximizeBand } = useStore.getState()
    maximizeBand('map')
    toggleBand('map')
    expect(collapsedOf()).toEqual({ map: true, events: true, timeline: true })
    expect(maximizedOf()).toEqual(none)
  })
})
