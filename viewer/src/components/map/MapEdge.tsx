import { BaseEdge, getBezierPath, type Edge, type EdgeProps } from '@xyflow/react'
import { useLayoutEffect, useMemo, useRef, useState } from 'react'

import { useStore } from '../../store/store'

/**
 * A message travelling along an edge, in session time: it leaves at `t0`
 * and arrives at `t1`, forward (source → target) or back. Drawn as a ball
 * riding the pipe, the pipe bulging around it.
 */
export interface Trip {
  t0: number
  t1: number
  dir: 1 | -1
  color: string
}

export type MapEdgeData = { trips: Trip[] }
export type MapEdgeType = Edge<MapEdgeData, 'mapEdge'>

/** How long a message takes to cross one edge, in session µs. */
export const TRAVEL_US = 300_000
/** The longest trip: a bypass edge spans two legs. */
const MAX_TRIP_US = 2 * TRAVEL_US
const BULGE = 18
const NONE: Trip[] = []

/** The trips under way at `t`; `trips` is sorted by `t0`. */
function activeTrips(trips: Trip[], t: number): Trip[] {
  let lo = 0
  let hi = trips.length
  while (lo < hi) {
    const mid = (lo + hi) >> 1
    if (trips[mid]!.t0 <= t) lo = mid + 1
    else hi = mid
  }
  const out: Trip[] = []
  for (let i = lo - 1; i >= 0 && trips[i]!.t0 > t - MAX_TRIP_US; i--) {
    if (trips[i]!.t1 > t) out.push(trips[i]!)
  }
  return out
}

export function MapEdgeView({
  id,
  sourceX,
  sourceY,
  targetX,
  targetY,
  sourcePosition,
  targetPosition,
  style,
  label,
  labelStyle,
  labelBgStyle,
  data,
}: EdgeProps<MapEdgeType>) {
  const [path, labelX, labelY] = getBezierPath({ sourceX, sourceY, sourcePosition, targetX, targetY, targetPosition })
  // Each edge follows the playhead on its own: a tick moves the balls
  // without rebuilding the graph.
  const playhead = useStore((s) => s.playhead)
  const endT = useStore((s) => s.model?.endT ?? 0)
  const t = playhead ?? endT
  const trips = data?.trips ?? NONE
  const active = useMemo(() => (trips.length ? activeTrips(trips, t) : NONE), [trips, t])
  const measure = useRef<SVGPathElement>(null)
  const [length, setLength] = useState(0)
  useLayoutEffect(() => {
    setLength(measure.current?.getTotalLength() ?? 0)
  }, [path])

  return (
    <>
      <BaseEdge
        id={id}
        path={path}
        style={style}
        label={label}
        labelX={labelX}
        labelY={labelY}
        labelStyle={labelStyle}
        labelShowBg
        labelBgStyle={labelBgStyle}
      />
      <path ref={measure} d={path} fill="none" stroke="none" style={{ pointerEvents: 'none' }} />
      {length > 0 &&
        measure.current &&
        active.map((trip, i) => {
          const f = Math.min(1, Math.max(0, (t - trip.t0) / (trip.t1 - trip.t0)))
          const along = (trip.dir === 1 ? f : 1 - f) * length
          const p = measure.current!.getPointAtLength(along)
          return (
            <g key={i} style={{ pointerEvents: 'none' }}>
              <path
                d={path}
                fill="none"
                stroke={trip.color}
                strokeOpacity={0.35}
                strokeWidth={7}
                strokeLinecap="round"
                strokeDasharray={`${BULGE} ${length + BULGE}`}
                strokeDashoffset={-(along - BULGE / 2)}
              />
              <circle cx={p.x} cy={p.y} r={3.5} fill={trip.color} stroke="#0f1118" strokeWidth={1} />
            </g>
          )
        })}
    </>
  )
}
