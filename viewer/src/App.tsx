import { useEffect, useRef, useState } from 'react'

import { Home } from './components/Home'
import { SessionWorkspace } from './components/SessionWorkspace'
import { Shell } from './components/Shell'
import { useStore } from './store/store'

export function App() {
  const route = useStore((s) => s.route)
  const boot = useStore((s) => s.boot)
  const toast = useStore((s) => s.toast)
  const booted = useRef(false)
  const [dragging, setDragging] = useState(false)

  useEffect(() => {
    if (booted.current) return
    booted.current = true
    boot()
  }, [boot])

  // Global keyboard shortcuts.
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null
      const typing = target && (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.isContentEditable)
      const s = useStore.getState()
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 'k') {
        e.preventDefault()
        document.getElementById('global-search')?.focus()
        return
      }
      if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === 's') {
        if (s.model) {
          e.preventDefault()
          s.saveTrace()
        }
        return
      }
      if (typing) {
        if (e.key === 'Escape') (target as HTMLElement).blur()
        return
      }
      if (e.key === 'Escape') {
        if (s.selection) s.select(null)
        else if (s.filters.vmKey) s.setFilters({ vmKey: null })
        return
      }
      if (!s.model) return
      if (e.key === 'i' && !e.metaKey && !e.ctrlKey && !e.altKey) {
        s.setInspectorOpen(!s.inspectorOpen)
        return
      }
      if (e.key === 'ArrowDown' || e.key === 'ArrowUp' || e.key === 'j' || e.key === 'k') {
        const sel = s.selection
        const events = s.model.events
        if (sel?.type === 'event') {
          const i = events.findIndex((ev) => ev.seq === sel.seq)
          const next = events[i + (e.key === 'ArrowDown' || e.key === 'j' ? 1 : -1)]
          if (next) {
            e.preventDefault()
            s.select({ type: 'event', seq: next.seq })
            s.setPlayhead(next.t)
          }
        } else if (events.length) {
          s.select({ type: 'event', seq: events[0]!.seq })
        }
      }
    }
    window.addEventListener('keydown', onKey)
    return () => window.removeEventListener('keydown', onKey)
  }, [])

  // Drag & drop of trace / map files anywhere.
  useEffect(() => {
    const onDragOver = (e: DragEvent) => {
      if (e.dataTransfer?.types.includes('Files')) {
        e.preventDefault()
        setDragging(true)
      }
    }
    const onDragLeave = (e: DragEvent) => {
      if (e.relatedTarget === null) setDragging(false)
    }
    const onDrop = (e: DragEvent) => {
      e.preventDefault()
      setDragging(false)
      const files = e.dataTransfer?.files
      if (!files?.length) return
      for (const file of files) {
        void file.text().then((text) => useStore.getState().openLocalText(file.name, text))
      }
    }
    window.addEventListener('dragover', onDragOver)
    window.addEventListener('dragleave', onDragLeave)
    window.addEventListener('drop', onDrop)
    return () => {
      window.removeEventListener('dragover', onDragOver)
      window.removeEventListener('dragleave', onDragLeave)
      window.removeEventListener('drop', onDrop)
    }
  }, [])

  return (
    <Shell>
      {route.name === 'home' ? <Home /> : <SessionWorkspace />}
      {dragging && (
        <div className="dropOverlay">
          <div className="dropOverlay__card">
            Drop a <code>.chassis-trace.json</code> / <code>.ndjson</code> trace or a <code>map.json</code>
          </div>
        </div>
      )}
      {toast && <div className="toast">{toast}</div>}
    </Shell>
  )
}
