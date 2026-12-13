import type { DuckMood } from '../../atoms/duck-icon/DuckIcon.svelte'

export type GanttStatus = 'todo' | 'doing' | 'done'

export interface GanttLane {
  id: string
  name: string
  mood?: DuckMood
}

export interface GanttTask {
  id: string
  laneId: string
  name: string
  /** Start, wall-clock time: YYYY-MM-DDTHH:mm. */
  start: string
  /** End, wall-clock time, exclusive: a 09:00–10:00 task fills four 15-minute slots. */
  end: string
  status?: GanttStatus
  /** Ids of tasks that must finish before this one starts. */
  dependsOn?: string[]
}

export interface Metrics {
  slotMinutes: number
  slotWidth: number
  rowHeight: number
  barHeight: number
}

export type LabelMode = 'inside' | 'truncated' | 'none'

export interface PlacedTask {
  task: GanttTask
  x: number
  y: number
  width: number
  /** Minutes since epoch, snapped to the slot grid. */
  start: number
  end: number
  label: LabelMode
}

export interface PlacedLane {
  lane: GanttLane
  y: number
  height: number
}

export interface Link {
  from: string
  to: string
  d: string
  conflict: boolean
}

export interface Span {
  label: string
  x: number
  width: number
}

const INSET = 3
/** Rough width of a label at 13px semibold, plus bar padding. */
const labelWidth = (name: string) => name.length * 7.4 + 20

/**
 * Times are wall-clock in the schedule's own time zone, and the math runs in
 * UTC so daylight-saving changes and the viewer's zone never shift a bar.
 */
export function parseTime(iso: string): number {
  const [date, time = '00:00'] = iso.trim().split(/[T ]/)
  const [y, mo, d] = date.split('-').map(Number)
  const [h, mi] = time.split(':').map(Number)
  return Date.UTC(y, mo - 1, d, h, mi) / 60_000
}

const fmt = (min: number, opts: Intl.DateTimeFormatOptions) =>
  new Intl.DateTimeFormat('en', { ...opts, timeZone: 'UTC' }).format(new Date(min * 60_000))

export const formatClock = (min: number) => fmt(min, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
export const formatDate = (min: number) => fmt(min, { weekday: 'short', month: 'short', day: 'numeric' })

export function layoutGantt(lanes: GanttLane[], tasks: GanttTask[], m: Metrics, now?: string) {
  const slot = m.slotMinutes
  const snapDown = (t: number) => Math.floor(t / slot) * slot
  const snapUp = (t: number) => Math.ceil(t / slot) * slot

  const known = tasks.filter((t) => lanes.some((l) => l.id === t.laneId))
  const times = known.flatMap((t) => [parseTime(t.start), parseTime(t.end)])
  if (now) times.push(parseTime(now))
  const anchor = times.length ? Math.min(...times) : parseTime(new Date().toISOString().slice(0, 16))
  const first = Math.floor(anchor / 60) * 60
  let last = Math.ceil((times.length ? Math.max(...times) : anchor + 60) / 60) * 60
  if (last <= first) last = first + 60

  const x = (t: number) => ((t - first) / slot) * m.slotWidth
  const width = x(last)

  const placed = new Map<string, PlacedTask>()
  const placedLanes: PlacedLane[] = []
  let y = 0

  for (const lane of lanes) {
    const own = known
      .filter((t) => t.laneId === lane.id)
      .map((task) => {
        const s = snapDown(parseTime(task.start))
        return { task, s, e: Math.max(s + slot, snapUp(parseTime(task.end))) }
      })
      .sort((a, b) => a.s - b.s || a.e - b.e)
    const rowEnds: number[] = []
    for (const { task, s, e } of own) {
      let row = rowEnds.findIndex((end) => end <= s)
      if (row === -1) row = rowEnds.push(e) - 1
      else rowEnds[row] = e
      const w = x(e) - x(s) - INSET * 2
      placed.set(task.id, {
        task,
        start: s,
        end: e,
        x: x(s) + INSET,
        width: w,
        y: y + row * m.rowHeight + (m.rowHeight - m.barHeight) / 2,
        label: labelWidth(task.name) <= w ? 'inside' : w >= 56 ? 'truncated' : 'none',
      })
    }
    const height = Math.max(1, rowEnds.length) * m.rowHeight
    placedLanes.push({ lane, y, height })
    y += height
  }

  const links: Link[] = []
  for (const to of placed.values()) {
    for (const fromId of to.task.dependsOn ?? []) {
      const from = placed.get(fromId)
      if (!from) continue
      links.push({ from: fromId, to: to.task.id, d: routeLink(from, to, m), conflict: to.start < from.end })
    }
  }

  const days: Span[] = []
  const hours: Span[] = []
  for (let t = first; t < last; t += 60) {
    const label = formatDate(t)
    const prev = days.at(-1)
    const hourWidth = x(t + 60) - x(t)
    if (prev?.label === label) prev.width += hourWidth
    else days.push({ label, x: x(t), width: hourWidth })
    hours.push({ label: formatClock(t), x: x(t), width: hourWidth })
  }

  return {
    first,
    days,
    hours,
    lanes: placedLanes,
    tasks: [...placed.values()],
    links,
    width,
    height: y,
    hourWidth: (60 / slot) * m.slotWidth,
    now: now ? { x: x(parseTime(now)), label: formatClock(parseTime(now)) } : null,
  }
}

/** Elbow route from the end of one bar to the start of another, with rounded corners. */
export function routeLink(from: PlacedTask, to: PlacedTask, m: Metrics): string {
  const x1 = from.x + from.width
  const y1 = from.y + m.barHeight / 2
  const x2 = to.x - 1
  const y2 = to.y + m.barHeight / 2

  if (Math.abs(y1 - y2) < 1 && x2 >= x1) return `M${x1} ${y1} H${x2}`

  let pts: [number, number][]
  if (x2 >= x1) {
    // Forward: step through the gap between the bars.
    const xm = x1 + Math.min(10, (x2 - x1) / 2)
    pts = [[x1, y1], [xm, y1], [xm, y2], [x2, y2]]
  } else {
    // Backward (a conflict): out, along the row boundary, back in.
    const gap = 8
    const down = y2 > y1 ? 1 : -1
    const ym = y1 + down * (m.rowHeight / 2)
    pts = [[x1, y1], [x1 + gap, y1], [x1 + gap, ym], [x2 - gap, ym], [x2 - gap, y2], [x2, y2]]
  }
  return roundedPath(pts, 6)
}

function roundedPath(pts: [number, number][], r: number) {
  let d = `M${pts[0][0]} ${pts[0][1]}`
  for (let i = 1; i < pts.length - 1; i++) {
    const [px, py] = pts[i - 1]
    const [cx, cy] = pts[i]
    const [nx, ny] = pts[i + 1]
    const inLen = Math.hypot(cx - px, cy - py)
    const outLen = Math.hypot(nx - cx, ny - cy)
    const k = Math.min(r, inLen / 2, outLen / 2)
    const ax = cx - ((cx - px) / (inLen || 1)) * k
    const ay = cy - ((cy - py) / (inLen || 1)) * k
    const bx = cx + ((nx - cx) / (outLen || 1)) * k
    const by = cy + ((ny - cy) / (outLen || 1)) * k
    d += ` L${ax} ${ay} Q${cx} ${cy} ${bx} ${by}`
  }
  const [lx, ly] = pts[pts.length - 1]
  return d + ` L${lx} ${ly}`
}
