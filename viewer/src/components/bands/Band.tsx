import { ChevronDown, ChevronRight, Maximize2, Minimize2 } from 'lucide-react'
import type { ReactNode } from 'react'

import type { BandLayout } from '../../store/store'
import './band.css'

export function Band({
  icon,
  title,
  meta,
  collapsedMeta,
  actions,
  keepActions,
  strip,
  /** Neither collapsible nor maximizable — the only band on screen. */
  fixed,
  layout,
  onToggle,
  onMaximize,
  children,
}: {
  icon: ReactNode
  title: string
  meta?: ReactNode
  /** Right-aligned summary shown while collapsed. */
  collapsedMeta?: ReactNode
  actions?: ReactNode
  /** Keep `actions` in the header while collapsed (a transport, say). */
  keepActions?: boolean
  /** A thin strip at the foot of the band, shown in both states. */
  strip?: ReactNode
  fixed?: boolean
  layout: BandLayout
  onToggle: () => void
  onMaximize: () => void
  children: ReactNode
}) {
  const collapsed = layout.collapsed
  // Weights sum to ~1; flexbox only hands out `sum(flex-grow)` of the free
  // space when that sum is below 1, so a lone expanded band would stop at
  // its own fraction of the column. Scaling keeps the ratios and fills.
  const flexGrow = layout.weight * 100
  return (
    <section
      className={`band${collapsed ? ' collapsed' : ''}${layout.maximized ? ' maximized' : ''}`}
      style={collapsed ? undefined : { flexGrow }}
    >
      <header className="band__header">
        {!fixed && (
          <button className="band__toggle" onClick={onToggle} aria-label={collapsed ? 'Expand' : 'Collapse'}>
            {collapsed ? <ChevronRight /> : <ChevronDown />}
          </button>
        )}
        <span className="band__icon">{icon}</span>
        <span className="band__title">{title}</span>
        {collapsed ? (
          <span className="band__meta mono">collapsed</span>
        ) : (
          meta && <span className="band__meta mono">{meta}</span>
        )}
        <span className="band__spacer" />
        {collapsed && !keepActions ? (
          <span className="band__meta mono">{collapsedMeta}</span>
        ) : (
          <>
            {actions}
            {!collapsed && !fixed && (
              <button className="btn ghost small band__max" onClick={onMaximize} title={layout.maximized ? 'Restore' : 'Maximize'}>
                {layout.maximized ? <Minimize2 /> : <Maximize2 />}
              </button>
            )}
          </>
        )}
      </header>
      {!collapsed && <div className="band__body">{children}</div>}
      {strip && <div className="band__strip">{strip}</div>}
    </section>
  )
}
