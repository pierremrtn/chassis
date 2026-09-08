// Time formatting. Event times are microseconds since the session start.

/** `00:00:04.430` — hours:minutes:seconds.millis. */
export function formatClock(us: number): string {
  const totalMs = Math.max(0, Math.floor(us / 1000))
  const ms = totalMs % 1000
  const totalS = Math.floor(totalMs / 1000)
  const s = totalS % 60
  const m = Math.floor(totalS / 60) % 60
  const h = Math.floor(totalS / 3600)
  const pad = (n: number, w = 2) => String(n).padStart(w, '0')
  return `${pad(h)}:${pad(m)}:${pad(s)}.${pad(ms, 3)}`
}

/** `00:04.430` without hours when the session is short. */
export function formatClockShort(us: number): string {
  const full = formatClock(us)
  return us < 3_600_000_000 ? full.slice(3) : full
}

/** A duration: `230 ms`, `1.4 s`, `42 µs`. */
export function formatDuration(us: number): string {
  if (us < 1000) return `${Math.round(us)} µs`
  if (us < 10_000) return `${(us / 1000).toFixed(1)} ms`
  if (us < 1_000_000) return `${Math.round(us / 1000)} ms`
  if (us < 60_000_000) return `${(us / 1_000_000).toFixed(us < 10_000_000 ? 1 : 0)} s`
  return `${Math.round(us / 60_000_000)} min`
}

/** Axis tick label: `4s`, `1.5s`, `250ms`. */
export function formatTick(us: number): string {
  if (us === 0) return '0s'
  if (us >= 1_000_000) {
    const s = us / 1_000_000
    return `${Number.isInteger(s) ? s : s.toFixed(1)}s`
  }
  return `${Math.round(us / 1000)}ms`
}

/** `today 14:02`, `yesterday 18:20`, `20 Aug 16:33`. */
export function formatRecordedAt(iso: string, now: Date = new Date()): string {
  const d = new Date(iso)
  if (Number.isNaN(d.getTime())) return iso
  const hhmm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`
  const sameDay = (a: Date, b: Date) =>
    a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth() && a.getDate() === b.getDate()
  if (sameDay(d, now)) return `today ${hhmm}`
  const yesterday = new Date(now)
  yesterday.setDate(now.getDate() - 1)
  if (sameDay(d, yesterday)) return `yesterday ${hhmm}`
  const month = d.toLocaleString('en', { month: 'short' })
  return `${d.getDate()} ${month} ${hhmm}`
}

/** `4,812` */
export function formatCount(n: number): string {
  return n.toLocaleString('en-US')
}
