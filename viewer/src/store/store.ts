// Global state (zustand): server connection, session list, the open
// session (file or live), selection/playhead/filters, band layout.
//
// The session model is mutable and versioned (see model/session.ts):
// `modelVersion` is bumped whenever events are applied, and components
// select it to re-render.
import { create } from 'zustand'
import { DEMO, sampleTraceUrl } from '../config'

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
import type { NodeKind, StaticMap } from '../model/graph'
import { msgNodeId, parseStaticMap, vmNodeId } from '../model/graph'
import { aliveEvents, applyEvents, buildSession, createSession, type SessionModel } from '../model/session'
import { encodeTraceDocument, parseTrace } from '../trace/parse'
import type { TraceEvent, TraceSession } from '../trace/types.gen'

export type Route = { name: 'home' } | { name: 'session'; id: string }

/**
 * What the viewer is for at the moment. `debug`: the session in time — map,
 * timeline, log, inspector. `overview`: the project's architecture — the map
 * and the type-level inspector, nothing dated.
 */
export type ViewerMode = 'debug' | 'overview'

/**
 * The recorder, on a live session. Events always flow into the view; the
 * recorder decides what a saved trace holds. `idle`: the view shows the
 * session as it comes, nothing is being kept for a file. `recording`: the
 * trace started at the Record press — the view restarted there, keeping
 * only what was alive (instances, their state, open flows), and its clock
 * starts on the next event. `stopped`: the recording is
 * complete and frozen; what arrives after it is not part of it. Save
 * writes it, Clear empties the view and goes back to `idle`.
 */
export type RecorderState = 'idle' | 'recording' | 'stopped'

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
/** What the map shows: the whole architecture, what this session used, or what is alive right now. */
export type MapShow = 'all' | 'used' | 'active'

export type BandKey = 'map' | 'timeline' | 'events'
const BAND_KEYS: BandKey[] = ['map', 'timeline', 'events']

export interface BandLayout {
  collapsed: boolean
  /** Flex weight of the band inside the workspace. */
  weight: number
  /** Alone on screen, the others folded — see `bandsWith`. */
  maximized: boolean
}

export interface Filters {
  /** Only the events that concern this name — the inspector's "Filter events to this". */
  subject: string | null
  eventsTab: EventsTab
  /** Map columns: the node kinds shown. */
  nodeKinds: Set<NodeKind>
  mapShow: MapShow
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
  recorder: RecorderState
  staticMap: StaticMap | null

  mode: ViewerMode
  /**
   * What is selected — highlighted in the log, the timeline, and the map,
   * and what the inspector shows when it is open.
   */
  selection: Selection | null
  /**
   * The inspector is on screen. A click on something opens it; stepping
   * through the log (↓ / ↑, the transport) moves the selection without
   * opening it; esc closes it, the selection staying where it is.
   */
  inspectorOpen: boolean
  /** Selections visited, for the inspector's ← and →; `historyAt` is the current one. */
  history: Selection[]
  historyAt: number
  /** Microseconds; null = end of session (live edge). */
  playhead: number | null
  /** The playhead advances by itself, `playbackSpeed` × real time. */
  playing: boolean
  playbackSpeed: number
  hoveredFlow: number | null
  filters: Filters
  /** The rows the Events band shows, in order — what ↓ / ↑ and the transport step through. */
  logEvents: { seq: number; t: number }[]
  bands: Record<BandKey, BandLayout>
  /** The `collapsed` flags maximize hid; restore brings them back. */
  bandsBeforeMaximize: Record<BandKey, boolean> | null
  toast: string | null
  /** A request to center the map on a node (nonce re-triggers); `select` also makes it the selection. */
  mapFocus: { nodeId: string; nonce: number; select: boolean } | null
  /** A request to bring one event into view everywhere (timeline, log, map). */
  focusRequest: { seq: number; t: number; nonce: number } | null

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

  // recorder (live sessions)
  /** Restart the view on what is alive and start a trace there. */
  startRecording(): void
  /** Complete the recording: the view freezes, later events are left out. */
  stopRecording(): void
  /** Restart the view on what is alive; live events flow in again. */
  clearTrace(): void
  /** Download what the view holds as a trace file. */
  saveTrace(): void

  // ui
  /** Select — and open the inspector on it, unless `inspect` is false and it is closed. */
  select(selection: Selection | null, options?: { inspect?: boolean }): void
  closeInspector(): void
  setMode(mode: ViewerMode): void
  historyBack(): void
  historyForward(): void
  setPlayhead(t: number | null): void
  setPlaying(playing: boolean): void
  setPlaybackSpeed(speed: number): void
  setHoveredFlow(id: number | null): void
  setFilters(patch: Partial<Filters>): void
  setLogEvents(entries: { seq: number; t: number }[]): void
  toggleBand(band: BandKey): void
  /** Maximize one band (the others fold), or `null` to restore the layout it hid. */
  maximizeBand(band: BandKey | null): void
  setBandWeight(band: BandKey, weight: number): void
  showToast(text: string): void
  focusMapNode(nodeId: string, select?: boolean): void
  /** Select an event and bring it into view in every band. */
  focusEvent(seq: number): void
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
    subject: null,
    eventsTab: 'log',
    nodeKinds: new Set(ALL_NODE_KINDS),
    // Debugging asks what is alive now, not what the architecture holds.
    mapShow: DEMO ? 'all' : 'active',
  }
}

function defaultBands(): ViewerState['bands'] {
  // The session in time takes the room; the map shows the moment's actors.
  return {
    map: { collapsed: false, weight: 0.26, maximized: false },
    events: { collapsed: false, weight: 0.4, maximized: false },
    timeline: { collapsed: false, weight: 0.34, maximized: false },
  }
}

/**
 * The layout with one band expanded or collapsed. Either way the maximized
 * layout is over: `maximized` means alone on screen, so a second band coming
 * up hands the column back to the weights, and folding the maximized band
 * leaves nothing to be maximized. Without this the maximized band kept a
 * flex-grow of 1 against the newcomer's weight and was squeezed to nothing.
 */
function bandsWith(s: Pick<ViewerState, 'bands'>, band: BandKey, collapsed: boolean): Pick<ViewerState, 'bands' | 'bandsBeforeMaximize'> {
  const bands = { ...s.bands }
  for (const key of BAND_KEYS) bands[key] = { ...bands[key], maximized: false, collapsed: key === band ? collapsed : bands[key].collapsed }
  return { bands, bandsBeforeMaximize: null }
}

export function routeFromLocation(): Route {
  const path = DEMO ? location.hash.slice(1) : location.pathname
  const m = /^\/session\/(.+)$/.exec(decodeURI(path))
  if (m?.[1]) return { name: 'session', id: decodeURIComponent(m[1]) }
  return { name: 'home' }
}

function pathFor(route: Route): string {
  return route.name === 'home' ? '/' : `/session/${encodeURIComponent(route.id)}`
}

const HISTORY_MAX = 200
const MODE_KEY = 'chassis.viewer.mode'

function storedMode(): ViewerMode {
  try {
    return localStorage.getItem(MODE_KEY) === 'overview' ? 'overview' : 'debug'
  } catch {
    return 'debug'
  }
}

function selectionKey(s: Selection): string {
  switch (s.type) {
    case 'event':
      return `event:${s.seq}`
    case 'flow':
      return `flow:${s.id}`
    case 'vm':
      return `vm:${s.key}`
    case 'node':
      return `node:${s.id}`
  }
}

let socket: ViewerSocket | null = null
let toastTimer: ReturnType<typeof setTimeout> | null = null
/** The live session's header as the server sent it: the origin every reset is computed from. */
let liveHeader: TraceSession | null = null
/**
 * The app's `t` of the first event after the last reset (Record, Clear);
 * the view's `t` is the app's minus this. `null`: the next event anchors it.
 */
let tOrigin: number | null = 0
/** Last seq received from the server, so a reconnect resumes there even after the view was reset. */
let liveCursor = 0

function shiftIso(iso: string, us: number): string {
  const ms = Date.parse(iso)
  return Number.isNaN(ms) ? iso : new Date(ms + Math.round(us / 1000)).toISOString()
}

/**
 * Applies live events to the view, rebased on the reset: the recording is a
 * trace of its own, `t = 0` at its first event and `startedAt` shifted to
 * match, so it opens without an empty lead.
 */
function ingest(model: SessionModel, events: TraceEvent[]): number {
  const first = events[0]
  if (!first) return 0
  if (tOrigin === null) {
    tOrigin = first.t
    if (liveHeader) model.session = { ...liveHeader, startedAt: shiftIso(liveHeader.startedAt, tOrigin) }
  }
  const origin = tOrigin
  return applyEvents(model, origin === 0 ? events : events.map((e) => ({ ...e, t: Math.max(0, e.t - origin) })))
}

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
        const { model, source, recorder } = state
        if (!model || source?.kind !== 'live' || source.id !== message.sessionId) return
        const last = message.events[message.events.length - 1]
        if (last) liveCursor = Math.max(liveCursor, last.seq)
        // A stopped recording is complete: what arrives after it is not part of it.
        if (recorder === 'stopped') return
        if (ingest(model, message.events) > 0) set({ modelVersion: model.version })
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
    liveHeader = source.kind === 'live' ? model.session : null
    tOrigin = 0
    liveCursor = model.lastSeq
    set({
      model,
      modelVersion: model.version,
      source,
      appConnected,
      recorder: 'idle',
      selection: null,
      inspectorOpen: false,
      history: [],
      historyAt: -1,
      // A recording opens at its start; a live session at the live edge.
      playhead: source.kind === 'live' ? null : 0,
      playing: false,
      hoveredFlow: null,
      focusRequest: null,
      filters: defaultFilters(),
      logEvents: [],
      bands: defaultBands(),
      bandsBeforeMaximize: null,
      error: null,
      loading: null,
    })
  }

  /**
   * A fresh view of the live session holding only what is alive at this
   * moment — instances, their state, open flows — at `t = 0`; the next
   * event anchors its time.
   */
  const resetView = (): boolean => {
    const { model, source } = get()
    if (!model || source?.kind !== 'live' || !liveHeader) return false
    const fresh = createSession(liveHeader, model.id)
    applyEvents(fresh, aliveEvents(model))
    tOrigin = null
    set({
      model: fresh,
      modelVersion: fresh.version,
      selection: null,
      inspectorOpen: false,
      history: [],
      historyAt: -1,
      playhead: null,
      playing: false,
      hoveredFlow: null,
      focusRequest: null,
      logEvents: [],
    })
    return true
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
    recorder: 'idle',
    staticMap: null,
    mode: storedMode(),
    selection: null,
    inspectorOpen: false,
    history: [],
    historyAt: -1,
    playhead: null,
    playing: false,
    playbackSpeed: 1,
    hoveredFlow: null,
    filters: defaultFilters(),
    logEvents: [],
    bands: defaultBands(),
    bandsBeforeMaximize: null,
    toast: null,
    mapFocus: null,
    focusRequest: null,

    navigate(route, replace = false) {
      const path = `${DEMO ? '#' : ''}${pathFor(route)}`
      if ((DEMO ? location.hash : location.pathname) !== path) {
        if (replace) history.replaceState(null, '', path)
        else history.pushState(null, '', path)
      }
      set({ route })
    },

    boot() {
      if (DEMO) {
        const route = routeFromLocation()
        set({ route })
        if (!location.hash || route.name === 'session') void get().openSample()
        window.addEventListener('popstate', () => {
          const route = routeFromLocation()
          set({ route })
          if (route.name === 'session' && !get().model) void get().openSample()
        })
        return
      }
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
      if (DEMO) return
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
      if (DEMO) return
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
          ensureSocket().subscribe(id, () => liveCursor)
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
        if (text.includes('"chassis-map"')) {
          // A trace may itself contain a map in its session header.
          let document: { format?: string } | null = null
          try {
            document = JSON.parse(text)
          } catch {
            // NDJSON trace: parsed line by line below.
          }
          if (document?.format === 'chassis-map') {
            get().loadStaticMapText(text)
            return
          }
        }
        const parsed = parseTrace(text)
        const model = buildSession(parsed.session, parsed.events, `local:${name}`)
        socket?.unsubscribe()
        installSession(model, { kind: 'local', name }, false)
        get().navigate({ name: 'session', id: 'local' })
      } catch (e) {
        set({ loading: null, error: `Could not open ${name}: ${e instanceof Error ? e.message : String(e)}` })
      }
    },

    async openSample() {
      set({ loading: 'Opening sample trace…', error: null })
      try {
        const res = await fetch(sampleTraceUrl)
        if (!res.ok) throw new Error(`sample not found (${res.status})`)
        get().openLocalText('sample.chassis-trace.json', await res.text())
      } catch (e) {
        set({ loading: null, error: e instanceof Error ? e.message : String(e) })
      }
    },

    closeSession() {
      socket?.unsubscribe()
      liveHeader = null
      set({ model: null, source: null, appConnected: false, recorder: 'idle', selection: null, inspectorOpen: false, playhead: null, playing: false, error: null })
      get().navigate({ name: 'home' })
    },

    async deleteRecording(id) {
      if (DEMO) return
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
        const model = get().model
        if (model) {
          // A manual import belongs to this session and is saved with it.
          model.session = { ...model.session, staticMap: { ...staticMap } }
          if (liveHeader) liveHeader = { ...liveHeader, staticMap: { ...staticMap } }
          model.version++
          set({ modelVersion: model.version })
        } else {
          set({ staticMap })
        }
        get().showToast(`Static map loaded · ${staticMap.nodes.length} nodes`)
      } catch (e) {
        set({ error: `Could not load map: ${e instanceof Error ? e.message : String(e)}` })
      }
    },

    startRecording() {
      if (resetView()) set({ recorder: 'recording' })
    },

    stopRecording() {
      if (get().recorder === 'recording') set({ recorder: 'stopped' })
    },

    clearTrace() {
      if (resetView()) set({ recorder: 'idle' })
    },

    saveTrace() {
      const { model, source } = get()
      if (!model) return
      if (model.events.length === 0) {
        get().showToast('Nothing to save yet')
        return
      }
      const app = model.session.app ?? 'session'
      const stamp = model.session.startedAt.replace(/[:.]/g, '').slice(0, 15)
      const name =
        source?.kind === 'local' ? source.name : `${app}-${stamp}.chassis-trace.json`
      downloadText(name, encodeTraceDocument(model.session, model.events))
      get().showToast(`Saved ${name}`)
    },

    select(selection, { inspect = true } = {}) {
      if (selection === null) {
        set({ selection: null, inspectorOpen: false })
        return
      }
      const { history, historyAt, inspectorOpen } = get()
      const open = inspectorOpen || inspect
      const current = history[historyAt]
      if (current && selectionKey(current) === selectionKey(selection)) {
        set({ selection, inspectorOpen: open })
        return
      }
      // A new selection drops whatever was ahead, like a browser's history.
      const next = [...history.slice(0, historyAt + 1), selection].slice(-HISTORY_MAX)
      set({ selection, inspectorOpen: open, history: next, historyAt: next.length - 1 })
    },

    closeInspector() {
      set({ inspectorOpen: false })
    },

    setMode(mode) {
      const { selection } = get()
      // The overview knows types, not moments: an instance, flow, or event
      // selection has no place there.
      set({ mode, selection: mode === 'overview' && selection && selection.type !== 'node' ? null : selection })
      try {
        localStorage.setItem(MODE_KEY, mode)
      } catch {
        // Private mode, storage full: the choice just does not persist.
      }
    },

    historyBack() {
      const { history, historyAt } = get()
      if (historyAt <= 0) return
      set({ selection: history[historyAt - 1]!, historyAt: historyAt - 1 })
    },

    historyForward() {
      const { history, historyAt } = get()
      if (historyAt >= history.length - 1) return
      set({ selection: history[historyAt + 1]!, historyAt: historyAt + 1 })
    },

    setPlayhead(t) {
      set({ playhead: t })
    },

    setPlaying(playing) {
      set({ playing })
    },

    setPlaybackSpeed(speed) {
      set({ playbackSpeed: speed })
    },

    setHoveredFlow(id) {
      if (get().hoveredFlow !== id) set({ hoveredFlow: id })
    },

    setFilters(patch) {
      set((s) => ({ filters: { ...s.filters, ...patch } }))
    },

    setLogEvents(entries) {
      set({ logEvents: entries })
    },

    toggleBand(band) {
      set((s) => bandsWith(s, band, !s.bands[band].collapsed))
    },

    maximizeBand(band) {
      set((s) => {
        const next = { ...s.bands }
        if (band === null) {
          // Restore: the bands maximize folded come back; the ones the user
          // had folded before stay so.
          for (const key of BAND_KEYS) next[key] = { ...next[key], maximized: false, collapsed: s.bandsBeforeMaximize?.[key] ?? next[key].collapsed }
          return { bands: next, bandsBeforeMaximize: null }
        }
        for (const key of BAND_KEYS) next[key] = { ...next[key], maximized: key === band, collapsed: key !== band }
        // Maximizing another band in a row keeps the first layout to restore.
        const before = s.bandsBeforeMaximize ?? { map: s.bands.map.collapsed, timeline: s.bands.timeline.collapsed, events: s.bands.events.collapsed }
        return { bands: next, bandsBeforeMaximize: before }
      })
    },

    setBandWeight(band, weight) {
      set((s) => ({ bands: { ...s.bands, [band]: { ...s.bands[band], weight } } }))
    },

    showToast(text) {
      if (toastTimer) clearTimeout(toastTimer)
      set({ toast: text })
      toastTimer = setTimeout(() => set({ toast: null }), 2600)
    },

    focusMapNode(nodeId, select = true) {
      set((s) => ({
        mapFocus: { nodeId, nonce: (s.mapFocus?.nonce ?? 0) + 1, select },
        ...(s.bands.map.collapsed ? bandsWith(s, 'map', false) : {}),
      }))
    },

    focusEvent(seq) {
      const { model } = get()
      const event = model?.events.find((e) => e.seq === seq)
      if (!model || !event) return
      get().select({ type: 'event', seq })
      set((s) => ({ playhead: event.t, focusRequest: { seq, t: event.t, nonce: (s.focusRequest?.nonce ?? 0) + 1 } }))
      const flow = 'dispatchId' in event && event.dispatchId !== undefined ? model.flows.get(event.dispatchId) : undefined
      const nodeId = flow ? msgNodeId(flow.messageType) : 'vm' in event && event.vm ? vmNodeId(event.vm.type) : null
      if (nodeId) get().focusMapNode(nodeId, false)
    },
  }
})

/** Selector helpers. */
export const useModel = () => useStore((s) => s.model)
export const useModelVersion = () => useStore((s) => s.modelVersion)
