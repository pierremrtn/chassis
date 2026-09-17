// Global state (zustand): server connection, session list, the open
// session (file or live), selection/playhead/filters, band layout.
//
// The session model is mutable and versioned (see model/session.ts):
// `modelVersion` is bumped whenever events are applied, and components
// select it to re-render.
import { create } from 'zustand'

import {
  ViewerSocket,
  deleteRecordings,
  deleteSession,
  downloadText,
  fetchHealth,
  fetchSessionTrace,
  fetchSessions,
  fetchStaticMap,
  type Health,
  type ServerMessage,
  type SessionSummary,
  type SocketStatus,
} from '../api/client'
import type { NodeKind, Provenance, StaticMap } from '../model/graph'
import { parseStaticMap } from '../model/graph'
import { applyEvents, buildSession, type SessionModel } from '../model/session'
import { encodeTraceDocument, parseTrace } from '../trace/parse'
import type { TraceEvent } from '../trace/types.gen'

export type Route = { name: 'home' } | { name: 'session'; id: string }

export type SessionSource =
  | { kind: 'live'; id: string }
  | { kind: 'file'; id: string; name: string }
  | { kind: 'local'; name: string }

export type Selection =
  | { type: 'event'; seq: number }
  | { type: 'vm'; key: string }
  | { type: 'node'; id: string }
  | { type: 'flow'; id: number }

export type EventsTab = 'log' | 'flow' | 'state' | 'errors'
export type MapScope = 'all' | 'reachable' | 'picked'

export interface BandLayout {
  collapsed: boolean
  /** Flex weight of the band inside the workspace. */
  weight: number
  maximized: boolean
}

export interface Filters {
  search: string
  eventsTab: EventsTab
  /** Restrict timeline + events to one ViewModel instance (track key). */
  vmKey: string | null
  followPlayhead: boolean
  mapScope: MapScope
  nodeKinds: Set<NodeKind>
  features: Set<string>
  provenance: Set<Provenance>
  pinned: Set<string>
  pickedNodes: Set<string>
}

export interface ViewerState {
  route: Route
  server: { status: SocketStatus; health: Health | null }
  sessions: SessionSummary[]
  sessionsError: string | null
  loading: string | null
  error: string | null

  model: SessionModel | null
  modelVersion: number
  source: SessionSource | null
  /** The app is connected (live sessions). */
  appConnected: boolean
  /** Following live events. "Stop" freezes the view; "Record" resumes. */
  recording: boolean
  staticMap: StaticMap | null

  selection: Selection | null
  /** Microseconds; null = end of session (live edge). */
  playhead: number | null
  hoveredFlow: number | null
  filters: Filters
  bands: { map: BandLayout; timeline: BandLayout; events: BandLayout }
  inspectorOpen: boolean
  /** The user closed the inspector: selecting no longer reopens it. */
  inspectorPinnedClosed: boolean
  toast: string | null
  /** A request to center the map on a node (nonce re-triggers). */
  mapFocus: { nodeId: string; nonce: number } | null

  // navigation
  navigate(route: Route, replace?: boolean): void
  boot(): void
  refreshSessions(): Promise<void>
  openSession(id: string): Promise<void>
  openLocalText(name: string, text: string): void
  openSample(): Promise<void>
  closeSession(): void
  loadStaticMapText(text: string): void
  /** Delete one recording from the server, or every one but the live sessions'. */
  deleteRecording(id: string | 'all'): Promise<void>

  // live
  stopRecording(): void
  resumeRecording(): void
  saveTrace(): void

  // ui
  select(selection: Selection | null): void
  setPlayhead(t: number | null): void
  setHoveredFlow(id: number | null): void
  setFilters(patch: Partial<Filters>): void
  toggleNodeKind(kind: NodeKind): void
  toggleFeature(feature: string): void
  toggleProvenance(p: Provenance): void
  togglePinned(id: string): void
  resetFilters(): void
  toggleBand(band: 'map' | 'timeline' | 'events'): void
  maximizeBand(band: 'map' | 'timeline' | 'events' | null): void
  setBandWeight(band: 'map' | 'timeline' | 'events', weight: number): void
  setInspectorOpen(open: boolean): void
  showToast(text: string): void
  focusMapNode(nodeId: string): void
}

export const ALL_NODE_KINDS: NodeKind[] = [
  'viewModel',
  'command',
  'readQuery',
  'watchQuery',
  'handler',
  'port',
  'implementation',
]

function defaultFilters(): Filters {
  return {
    search: '',
    eventsTab: 'log',
    vmKey: null,
    followPlayhead: false,
    mapScope: 'all',
    nodeKinds: new Set(ALL_NODE_KINDS),
    features: new Set(),
    provenance: new Set<Provenance>(['inferred', 'confirmed', 'runtime-only']),
    pinned: new Set(),
    pickedNodes: new Set(),
  }
}

function defaultBands(): ViewerState['bands'] {
  return {
    map: { collapsed: false, weight: 0.38, maximized: false },
    timeline: { collapsed: false, weight: 0.32, maximized: false },
    events: { collapsed: false, weight: 0.3, maximized: false },
  }
}

export function routeFromLocation(): Route {
  const m = /^\/session\/(.+)$/.exec(decodeURI(location.pathname))
  if (m?.[1]) return { name: 'session', id: decodeURIComponent(m[1]) }
  return { name: 'home' }
}

function pathFor(route: Route): string {
  return route.name === 'home' ? '/' : `/session/${encodeURIComponent(route.id)}`
}

let socket: ViewerSocket | null = null
let toastTimer: ReturnType<typeof setTimeout> | null = null
/** Events received while recording is stopped, applied on resume. */
let parked: TraceEvent[] = []

export const useStore = create<ViewerState>((set, get) => {
  const handleMessage = (message: ServerMessage) => {
    const state = get()
    switch (message.type) {
      case 'sessions':
      case 'session-started':
        void state.refreshSessions()
        break
      case 'session-ended': {
        if (state.source?.kind === 'live' && state.source.id === message.sessionId) {
          set({ appConnected: false })
        }
        void state.refreshSessions()
        break
      }
      case 'session': {
        if (state.source?.kind === 'live' && state.source.id === message.sessionId) {
          set({ appConnected: message.live })
        }
        break
      }
      case 'events': {
        const { model, source, recording } = state
        if (!model || source?.kind !== 'live' || source.id !== message.sessionId) return
        if (!recording) {
          parked.push(...message.events)
          return
        }
        if (applyEvents(model, message.events) > 0) set({ modelVersion: model.version })
        break
      }
      case 'error':
        if (message.sessionId && state.source?.kind === 'live' && state.source.id === message.sessionId) {
          set({ error: message.message })
        }
        break
      default:
        break
    }
  }

  const ensureSocket = () => {
    if (socket) return socket
    socket = new ViewerSocket({
      onStatus: (status) => {
        set((s) => ({ server: { ...s.server, status } }))
        if (status === 'open') {
          void fetchHealth().then((health) => set((s) => ({ server: { ...s.server, health } })))
          void get().refreshSessions()
        }
      },
      onMessage: handleMessage,
    })
    socket.connect()
    return socket
  }

  const installSession = (model: SessionModel, source: SessionSource, appConnected: boolean) => {
    parked = []
    set({
      model,
      modelVersion: model.version,
      source,
      appConnected,
      recording: true,
      selection: null,
      playhead: null,
      hoveredFlow: null,
      filters: { ...defaultFilters(), pinned: new Set(), pickedNodes: new Set() },
      bands: defaultBands(),
      error: null,
      loading: null,
    })
  }

  return {
    route: { name: 'home' },
    server: { status: 'closed', health: null },
    sessions: [],
    sessionsError: null,
    loading: null,
    error: null,
    model: null,
    modelVersion: 0,
    source: null,
    appConnected: false,
    recording: true,
    staticMap: null,
    selection: null,
    playhead: null,
    hoveredFlow: null,
    filters: defaultFilters(),
    bands: defaultBands(),
    inspectorOpen: true,
    inspectorPinnedClosed: false,
    toast: null,
    mapFocus: null,

    navigate(route, replace = false) {
      const path = pathFor(route)
      if (location.pathname !== path) {
        if (replace) history.replaceState(null, '', path)
        else history.pushState(null, '', path)
      }
      set({ route })
    },

    boot() {
      ensureSocket()
      void fetchStaticMap().then((staticMap) => {
        if (staticMap) set({ staticMap })
      })
      const route = routeFromLocation()
      set({ route })
      if (route.name === 'session' && route.id !== 'local') void get().openSession(route.id)
      else if (route.name === 'session') get().navigate({ name: 'home' }, true)
      window.addEventListener('popstate', () => {
        const r = routeFromLocation()
        set({ route: r })
        if (r.name === 'session' && r.id !== 'local' && get().source?.kind !== 'local') {
          const src = get().source
          if (!src || ('id' in src && src.id !== r.id)) void get().openSession(r.id)
        }
      })
    },

    async refreshSessions() {
      try {
        const sessions = await fetchSessions()
        set({ sessions, sessionsError: null })
        const { source } = get()
        if (source?.kind === 'live') {
          const mine = sessions.find((s) => s.id === source.id)
          if (mine) set({ appConnected: mine.live })
        }
      } catch (e) {
        set({ sessionsError: e instanceof Error ? e.message : String(e) })
      }
    },

    async openSession(id) {
      const s = get()
      if (s.source && 'id' in s.source && s.source.id === id && s.model) {
        s.navigate({ name: 'session', id })
        return
      }
      set({ loading: `Opening ${id}…`, error: null })
      try {
        // Opened by URL before the list arrived: fetch it, so the session's
        // live status is known rather than guessed.
        let summary = s.sessions.find((x) => x.id === id)
        if (!summary) {
          await s.refreshSessions()
          summary = get().sessions.find((x) => x.id === id)
        }
        const parsed = await fetchSessionTrace(id)
        const model = buildSession(parsed.session, parsed.events, id)
        const isLive = summary ? summary.source === 'live' : !id.startsWith('file:')
        if (isLive) {
          socket?.unsubscribe()
          installSession(model, { kind: 'live', id }, summary?.live ?? true)
          ensureSocket().subscribe(id, () => get().model?.lastSeq ?? 0)
        } else {
          socket?.unsubscribe()
          installSession(model, { kind: 'file', id, name: summary?.fileName ?? id }, false)
        }
        get().navigate({ name: 'session', id })
      } catch (e) {
        set({ loading: null, error: e instanceof Error ? e.message : String(e) })
      }
    },

    openLocalText(name, text) {
      try {
        if (name.endsWith('.json') && text.includes('"chassis-map"')) {
          get().loadStaticMapText(text)
          return
        }
        const parsed = parseTrace(text)
        const model = buildSession(parsed.session, parsed.events, `local:${name}`)
        socket?.unsubscribe()
        installSession(model, { kind: 'local', name }, false)
        get().navigate({ name: 'session', id: 'local' })
      } catch (e) {
        set({ error: `Could not open ${name}: ${e instanceof Error ? e.message : String(e)}` })
      }
    },

    async openSample() {
      set({ loading: 'Opening sample trace…', error: null })
      try {
        const res = await fetch('/sample.chassis-trace.json')
        if (!res.ok) throw new Error(`sample not found (${res.status})`)
        get().openLocalText('sample.chassis-trace.json', await res.text())
      } catch (e) {
        set({ loading: null, error: e instanceof Error ? e.message : String(e) })
      }
    },

    closeSession() {
      socket?.unsubscribe()
      parked = []
      set({ model: null, source: null, appConnected: false, selection: null, playhead: null, error: null })
      get().navigate({ name: 'home' })
    },

    async deleteRecording(id) {
      try {
        if (id === 'all') {
          const n = await deleteRecordings()
          get().showToast(n === 1 ? '1 recording deleted' : `${n} recordings deleted`)
        } else {
          const { source } = get()
          if (source && 'id' in source && source.id === id) get().closeSession()
          await deleteSession(id)
          get().showToast('Recording deleted')
        }
      } catch (e) {
        set({ sessionsError: e instanceof Error ? e.message : String(e) })
      }
      await get().refreshSessions()
    },

    loadStaticMapText(text) {
      try {
        const staticMap = parseStaticMap(JSON.parse(text))
        set({ staticMap })
        get().showToast(`Static map loaded · ${staticMap.nodes.length} nodes`)
      } catch (e) {
        set({ error: `Could not load map: ${e instanceof Error ? e.message : String(e)}` })
      }
    },

    stopRecording() {
      set({ recording: false })
    },

    resumeRecording() {
      const { model } = get()
      if (model && parked.length) {
        applyEvents(model, parked)
        parked = []
        set({ recording: true, modelVersion: model.version })
      } else {
        set({ recording: true })
      }
    },

    saveTrace() {
      const { model, source } = get()
      if (!model) return
      const app = model.session.app ?? 'session'
      const stamp = model.session.startedAt.replace(/[:.]/g, '').slice(0, 15)
      const name =
        source?.kind === 'local' ? source.name : `${app}-${stamp}.chassis-trace.json`
      downloadText(name, encodeTraceDocument(model.session, model.events))
      get().showToast(`Saved ${name}`)
    },

    select(selection) {
      const { inspectorOpen, inspectorPinnedClosed } = get()
      set({ selection, inspectorOpen: selection && !inspectorPinnedClosed ? true : inspectorOpen })
    },

    setPlayhead(t) {
      set({ playhead: t })
    },

    setHoveredFlow(id) {
      if (get().hoveredFlow !== id) set({ hoveredFlow: id })
    },

    setFilters(patch) {
      set((s) => ({ filters: { ...s.filters, ...patch } }))
    },

    toggleNodeKind(kind) {
      set((s) => {
        const next = new Set(s.filters.nodeKinds)
        if (next.has(kind)) next.delete(kind)
        else next.add(kind)
        return { filters: { ...s.filters, nodeKinds: next } }
      })
    },

    toggleFeature(feature) {
      set((s) => {
        const next = new Set(s.filters.features)
        if (next.has(feature)) next.delete(feature)
        else next.add(feature)
        return { filters: { ...s.filters, features: next } }
      })
    },

    toggleProvenance(p) {
      set((s) => {
        const next = new Set(s.filters.provenance)
        if (next.has(p)) next.delete(p)
        else next.add(p)
        return { filters: { ...s.filters, provenance: next } }
      })
    },

    togglePinned(id) {
      set((s) => {
        const next = new Set(s.filters.pinned)
        if (next.has(id)) next.delete(id)
        else next.add(id)
        return { filters: { ...s.filters, pinned: next } }
      })
    },

    resetFilters() {
      set({ filters: defaultFilters() })
    },

    toggleBand(band) {
      set((s) => ({
        bands: { ...s.bands, [band]: { ...s.bands[band], collapsed: !s.bands[band].collapsed, maximized: false } },
      }))
    },

    maximizeBand(band) {
      set((s) => {
        const next = { ...s.bands }
        for (const key of ['map', 'timeline', 'events'] as const) {
          next[key] = { ...next[key], maximized: band === key, collapsed: band !== null && band !== key ? true : band === key ? false : next[key].collapsed }
        }
        return { bands: next }
      })
    },

    setBandWeight(band, weight) {
      set((s) => ({ bands: { ...s.bands, [band]: { ...s.bands[band], weight } } }))
    },

    setInspectorOpen(open) {
      set({ inspectorOpen: open, inspectorPinnedClosed: !open })
    },

    showToast(text) {
      if (toastTimer) clearTimeout(toastTimer)
      set({ toast: text })
      toastTimer = setTimeout(() => set({ toast: null }), 2600)
    },

    focusMapNode(nodeId) {
      set((s) => ({
        mapFocus: { nodeId, nonce: (s.mapFocus?.nonce ?? 0) + 1 },
        bands: s.bands.map.collapsed ? { ...s.bands, map: { ...s.bands.map, collapsed: false } } : s.bands,
      }))
    },
  }
})

/** Selector helpers. */
export const useModel = () => useStore((s) => s.model)
export const useModelVersion = () => useStore((s) => s.modelVersion)
