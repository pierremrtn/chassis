import { beforeEach, describe, expect, it } from 'vitest'

import { useStore } from './store'

const bands = () => useStore.getState().bands
const collapsedOf = () => ({ map: bands().map.collapsed, events: bands().events.collapsed, timeline: bands().timeline.collapsed })
const maximizedOf = () => ({ map: bands().map.maximized, events: bands().events.maximized, timeline: bands().timeline.maximized })
const none = { map: false, events: false, timeline: false }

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
