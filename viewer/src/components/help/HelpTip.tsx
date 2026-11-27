import { CircleHelp } from 'lucide-react'
import { useEffect, useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import { createPortal } from 'react-dom'

import type { HelpInfo } from './policyHelp'
import './help.css'

type Anchor = Pick<DOMRect, 'left' | 'right' | 'top' | 'bottom'>

/** A portal keeps help out of clipped/virtualized rows; clamp it to the viewport. */
export function FloatingTooltip({ anchor, children, id, passive, onPointerEnter, onPointerLeave }: {
  anchor: Anchor
  children: ReactNode
  id?: string
  passive?: boolean
  onPointerEnter?: () => void
  onPointerLeave?: () => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  const [position, setPosition] = useState<{ left: number; top: number } | null>(null)
  const { left, right, top, bottom } = anchor
  useLayoutEffect(() => {
    const el = ref.current!
    const rect = el.getBoundingClientRect()
    const x = Math.max(12, Math.min(left, window.innerWidth - rect.width - 12))
    const y = bottom + 8 + rect.height <= window.innerHeight - 12 ? bottom + 8 : top - rect.height - 8
    const next = { left: x, top: Math.max(12, Math.min(y, window.innerHeight - rect.height - 12)) }
    setPosition((prev) => prev?.left === next.left && prev.top === next.top ? prev : next)
  }, [left, right, top, bottom, children])

  return createPortal(
    <div
      ref={ref}
      id={id}
      role="tooltip"
      className={`helpTooltip${passive ? ' passive' : ''}`}
      style={position ?? { left: 0, top: 0, visibility: 'hidden' }}
      onPointerEnter={onPointerEnter}
      onPointerLeave={onPointerLeave}
      onClick={(e) => e.stopPropagation()}
      onPointerDown={(e) => e.stopPropagation()}
    >
      {children}
    </div>,
    document.body,
  )
}

export function HelpContent({ info }: { info: HelpInfo }) {
  return (
    <div className="helpContent">
      <div className="helpContent__title">{info.title}</div>
      <strong className="helpContent__summary">{info.summary}</strong>
      <p>{info.detail}</p>
      <div className="helpContent__scope">
        <span>Applies to the same key within one ViewModel instance.</span>
        {info.scope && <span className="mono">{info.scope}</span>}
      </div>
    </div>
  )
}

/** Hover, keyboard focus, or a tap opens the same explanation. */
export function HelpTip({ info, children, className = '', marker = true, onActivate }: {
  info: HelpInfo
  children: ReactNode
  className?: string
  marker?: boolean
  onActivate?: () => void
}) {
  const id = useId()
  const ref = useRef<HTMLButtonElement>(null)
  const timer = useRef<ReturnType<typeof setTimeout> | undefined>(undefined)
  const [anchor, setAnchor] = useState<Anchor | null>(null)
  const keep = () => clearTimeout(timer.current)
  const open = () => {
    keep()
    setAnchor(ref.current!.getBoundingClientRect())
  }
  const leave = () => {
    keep()
    timer.current = setTimeout(() => {
      if (document.activeElement !== ref.current) setAnchor(null)
    }, 120)
  }
  useEffect(() => () => clearTimeout(timer.current), [])
  useEffect(() => {
    if (!anchor) return
    const close = () => setAnchor(null)
    const escape = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.stopPropagation()
        close()
      }
    }
    const scroll = (e: Event) => {
      if (e.target instanceof Element && e.target.closest('.helpTooltip')) return
      close()
    }
    document.addEventListener('keydown', escape)
    window.addEventListener('scroll', scroll, true)
    window.addEventListener('resize', close)
    return () => {
      document.removeEventListener('keydown', escape)
      window.removeEventListener('scroll', scroll, true)
      window.removeEventListener('resize', close)
    }
  }, [anchor])

  return (
    <>
      <button
        ref={ref}
        type="button"
        className={`helpTip${marker ? ' helpTip--label' : ''} ${className}`}
        aria-describedby={anchor ? id : undefined}
        onPointerEnter={open}
        onPointerLeave={leave}
        onFocus={open}
        onBlur={() => { keep(); setAnchor(null) }}
        onClick={(e) => {
          e.stopPropagation()
          if (onActivate) { setAnchor(null); onActivate() }
          else open()
        }}
      >
        {marker ? <><span className="helpTip__label">{children}</span><CircleHelp size={12} aria-hidden="true" /></> : children}
      </button>
      {anchor && <FloatingTooltip anchor={anchor} id={id} onPointerEnter={keep} onPointerLeave={leave}><HelpContent info={info} /></FloatingTooltip>}
    </>
  )
}
