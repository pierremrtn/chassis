import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

const trace = JSON.stringify({
  format: 'chassis-trace', version: 1,
  session: { id: 'demo', startedAt: '2026-09-20T00:00:00Z', handlers: [] },
  events: [{ seq: 1, t: 0, kind: 'custom', name: 'ready', data: {} }],
})

describe('static demo', () => {
  beforeEach(() => {
    vi.resetModules()
    vi.stubEnv('MODE', 'demo')
    vi.stubEnv('BASE_URL', './')
    const location = new URL('https://example.test/project/demo/')
    vi.stubGlobal('location', location)
    vi.stubGlobal('history', {
      pushState: vi.fn((_state, _unused, url) => { location.href = new URL(url, location).href }),
      replaceState: vi.fn((_state, _unused, url) => { location.href = new URL(url, location).href }),
    })
    vi.stubGlobal('window', { addEventListener: vi.fn() })
    vi.stubGlobal('WebSocket', vi.fn(() => { throw new Error('Demo must never open a socket') }))
    vi.stubGlobal('fetch', vi.fn(async () => new Response(trace)))
  })
  afterEach(() => { vi.unstubAllGlobals(); vi.unstubAllEnvs() })

  it('preloads the sample without API requests and navigates under a static subdirectory', async () => {
    const { useStore } = await import('./store')
    useStore.getState().boot()
    await vi.waitFor(() => expect(useStore.getState().model?.events).toHaveLength(1))
    expect(fetch).toHaveBeenCalledExactlyOnceWith('./sample.chassis-trace.json')
    expect(WebSocket).not.toHaveBeenCalled()
    expect(useStore.getState().filters.mapShow).toBe('all')
    expect(location.pathname).toBe('/project/demo/')
    expect(location.hash).toBe('#/session/local')
    useStore.getState().navigate({ name: 'home' })
    expect(location.pathname).toBe('/project/demo/')
    expect(location.hash).toBe('#/')
    await useStore.getState().refreshSessions()
    await useStore.getState().openSession('live-id')
    await useStore.getState().deleteRecording('all')
    expect(fetch).toHaveBeenCalledTimes(1)
  })

  it('refreshing a session link reloads the bundled trace', async () => {
    location.hash = '#/session/local'
    const { useStore } = await import('./store')
    useStore.getState().boot()
    await vi.waitFor(() => expect(useStore.getState().model?.session.id).toBe('demo'))
    expect(WebSocket).not.toHaveBeenCalled()
    expect(location.pathname).toBe('/project/demo/')
  })

  it('reports a missing demo trace without starting a reconnect loop', async () => {
    vi.mocked(fetch).mockResolvedValue(new Response('Not found', { status: 404 }))
    const { useStore } = await import('./store')
    useStore.getState().boot()
    await vi.waitFor(() => expect(useStore.getState().error).toContain('sample not found'))
    expect(useStore.getState().loading).toBeNull()
    expect(WebSocket).not.toHaveBeenCalled()
  })

  it('reports an invalid bundled trace and stops loading', async () => {
    vi.mocked(fetch).mockResolvedValue(new Response('not a trace'))
    const { useStore } = await import('./store')
    useStore.getState().boot()
    await vi.waitFor(() => expect(useStore.getState().error).toContain('Could not open'))
    expect(useStore.getState().loading).toBeNull()
    expect(WebSocket).not.toHaveBeenCalled()
  })
})
