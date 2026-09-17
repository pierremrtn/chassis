import { useEffect, useRef, useState, type RefObject } from 'react'

import './overlay-scrollbar.css'

/** How long the thumbs linger after the last scroll. */
const LINGER_MS = 900
/** The pointer this close to an edge reveals the thumbs and keeps them. */
const EDGE_PX = 14
const MIN_THUMB = 24
const THICKNESS = 6
const INSET = 2

interface Thumb {
  start: number
  size: number
}

function thumbOf(scroll: number, total: number, view: number): Thumb | null {
  if (total <= view + 1) return null
  const size = Math.max(MIN_THUMB, (view / total) * view)
  return { start: (scroll / (total - view)) * (view - size), size }
}

interface Geometry {
  v: Thumb | null
  h: Thumb | null
  /** Where the thumbs go, relative to the sticky anchor. */
  right: number
  bottom: number
  dx: number
  dy: number
}

/**
 * Scrollbars drawn over the content of `scroller` — nothing reserves a
 * gutter. A thin thumb per overflowing axis, shown while scrolling, while the
 * pointer is near that edge, and while dragged; native scrollbars are hidden
 * globally (index.css). Render it as the first child of the scrolling
 * element: it anchors itself to the scrollport with `position: sticky`.
 */
export function OverlayScrollbar({ scroller }: { scroller: RefObject<HTMLElement | null> }) {
  const [geometry, setGeometry] = useState<Geometry>({ v: null, h: null, right: 0, bottom: 0, dx: 0, dy: 0 })
  const [shown, setShown] = useState(false)
  const [dragging, setDragging] = useState<'v' | 'h' | null>(null)
  const nearEdge = useRef(false)
  const draggingRef = useRef(false)
  const hideTimer = useRef<number | undefined>(undefined)

  useEffect(() => {
    const el = scroller.current
    if (!el) return
    const measure = () => {
      // The anchor sits at the content-box origin: before the scroll passes
      // the padding, it is that far from the scrollport's edge.
      const cs = getComputedStyle(el)
      const padL = parseFloat(cs.paddingLeft) || 0
      const padT = parseFloat(cs.paddingTop) || 0
      setGeometry({
        v: thumbOf(el.scrollTop, el.scrollHeight, el.clientHeight),
        h: thumbOf(el.scrollLeft, el.scrollWidth, el.clientWidth),
        right: el.clientWidth - THICKNESS - INSET,
        bottom: el.clientHeight - THICKNESS - INSET,
        dx: Math.max(0, padL - el.scrollLeft),
        dy: Math.max(0, padT - el.scrollTop),
      })
    }
    const linger = () => {
      window.clearTimeout(hideTimer.current)
      hideTimer.current = window.setTimeout(() => {
        if (!nearEdge.current && !draggingRef.current) setShown(false)
      }, LINGER_MS)
    }
    const onScroll = () => {
      measure()
      setShown(true)
      linger()
    }
    const onPointerMove = (e: PointerEvent) => {
      const r = el.getBoundingClientRect()
      const near = e.clientX > r.right - EDGE_PX || e.clientY > r.bottom - EDGE_PX
      const was = nearEdge.current
      nearEdge.current = near
      if (near && !was) {
        measure()
        setShown(true)
        window.clearTimeout(hideTimer.current)
      } else if (!near && was) {
        linger()
      }
    }
    const onPointerLeave = () => {
      nearEdge.current = false
      linger()
    }
    el.addEventListener('scroll', onScroll, { passive: true })
    el.addEventListener('pointermove', onPointerMove)
    el.addEventListener('pointerleave', onPointerLeave)
    const ro = new ResizeObserver(measure)
    ro.observe(el)
    measure()
    return () => {
      el.removeEventListener('scroll', onScroll)
      el.removeEventListener('pointermove', onPointerMove)
      el.removeEventListener('pointerleave', onPointerLeave)
      ro.disconnect()
      window.clearTimeout(hideTimer.current)
    }
  }, [scroller])

  const startDrag = (axis: 'v' | 'h') => (e: React.PointerEvent<HTMLDivElement>) => {
    const el = scroller.current
    if (!el || e.button !== 0) return
    e.preventDefault()
    e.stopPropagation()
    const thumb = e.currentTarget
    thumb.setPointerCapture(e.pointerId)
    const view = axis === 'v' ? el.clientHeight : el.clientWidth
    const total = axis === 'v' ? el.scrollHeight : el.scrollWidth
    const size = Math.max(MIN_THUMB, (view / total) * view)
    // One thumb pixel is this many content pixels.
    const ratio = (total - view) / Math.max(1, view - size)
    const origin = axis === 'v' ? e.clientY : e.clientX
    const startScroll = axis === 'v' ? el.scrollTop : el.scrollLeft
    draggingRef.current = true
    setDragging(axis)
    const onMove = (ev: PointerEvent) => {
      const delta = (axis === 'v' ? ev.clientY : ev.clientX) - origin
      if (axis === 'v') el.scrollTop = startScroll + delta * ratio
      else el.scrollLeft = startScroll + delta * ratio
    }
    const onUp = () => {
      thumb.removeEventListener('pointermove', onMove)
      thumb.removeEventListener('pointerup', onUp)
      thumb.removeEventListener('pointercancel', onUp)
      draggingRef.current = false
      setDragging(null)
      window.clearTimeout(hideTimer.current)
      hideTimer.current = window.setTimeout(() => {
        if (!nearEdge.current) setShown(false)
      }, LINGER_MS)
    }
    thumb.addEventListener('pointermove', onMove)
    thumb.addEventListener('pointerup', onUp)
    thumb.addEventListener('pointercancel', onUp)
  }

  const visible = shown || dragging !== null
  return (
    <div className="osb" aria-hidden="true">
      {geometry.v && (
        <div
          className={`osb__thumb v${visible ? ' shown' : ''}${dragging === 'v' ? ' dragging' : ''}`}
          style={{ left: geometry.right - geometry.dx, top: geometry.v.start - geometry.dy, height: geometry.v.size }}
          onPointerDown={startDrag('v')}
        />
      )}
      {geometry.h && (
        <div
          className={`osb__thumb h${visible ? ' shown' : ''}${dragging === 'h' ? ' dragging' : ''}`}
          style={{ top: geometry.bottom - geometry.dy, left: geometry.h.start - geometry.dx, width: geometry.h.size }}
          onPointerDown={startDrag('h')}
        />
      )}
    </div>
  )
}
