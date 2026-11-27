import { AlertTriangle, ArrowRight, ArrowUpRight, Box, Braces, Check, Circle, GitBranch, Radio, Square, type LucideIcon } from 'lucide-react'

import type { TraceEvent } from '../../trace/types.gen'

/** Presentation only: raw event kinds remain available in tooltips. */
export function eventLabel(kind: TraceEvent['kind']): string {
  if (kind === 'viewModelCreated') return 'ViewModel created'
  if (kind === 'viewModelDisposed') return 'ViewModel disposed'
  const words = kind.replace(/([a-z])([A-Z])/g, '$1 $2')
  return words.charAt(0).toUpperCase() + words.slice(1).toLowerCase()
}

const icons: Partial<Record<TraceEvent['kind'], LucideIcon>> = {
  viewModelCreated: Box,
  viewModelDisposed: Square,
  dispatchRequested: ArrowUpRight,
  dispatchSent: ArrowRight,
  policyOutcome: GitBranch,
  resultReceived: Check,
  watchStarted: Radio,
  watchEmission: Radio,
  watchEnded: Square,
  stateChanged: Braces,
  eventSent: ArrowUpRight,
  uncaughtError: AlertTriangle,
}

export function EventSymbol({ kind, error = false }: { kind: TraceEvent['kind']; error?: boolean }) {
  const Icon = error ? AlertTriangle : icons[kind] ?? Circle
  return <Icon className="eventSymbol" size={14} strokeWidth={1.7} aria-hidden="true" />
}
