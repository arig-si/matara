import type { HTMLAnchorAttributes } from 'svelte/elements'
import type { DuckMood } from '../../atoms/duck-icon/DuckIcon.svelte'

export type GanttStatus = 'todo' | 'doing' | 'done'
export type GanttSegmentKind = 'working' | 'needs-you' | 'on-hold'

export interface GanttLane {
  id: string
  name: string
  mood?: DuckMood
  detail?: string
  mark?: string
  link?: HTMLAnchorAttributes
  selected?: boolean
}

export interface GanttSegment {
  kind: GanttSegmentKind
  start: string
  end: string
}

export interface GanttTask {
  id: string
  laneId: string
  name: string
  start: string
  end: string
  status?: GanttStatus
  segments?: GanttSegment[]
  dependsOn?: string[]
}

export interface GanttGap {
  start: string
  end: string
  reason: string
}

export interface Metrics {
  slotMinutes: number
  slotWidth: number
  rowHeight: number
  barHeight: number
  gapWidth: number
}

export type LabelMode = 'inside' | 'truncated' | 'none'

export interface PlacedSegment {
  kind: GanttSegmentKind
  start: number
  end: number
  x: number
  width: number
}

export interface PlacedTask {
  task: GanttTask
  x: number
  y: number
  width: number
  start: number
  end: number
  segments: PlacedSegment[] | null
  label: LabelMode
  labelRoom: number
}

export interface PlacedLane {
  lane: GanttLane
  y: number
  height: number
  tasks: PlacedTask[]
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

export interface Piece {
  from: number
  to: number
  x: number
  width: number
}

export interface PlacedGap extends Piece {
  reason: string
  duration: string
}

export interface Tick {
  x: number
  label: string
}

const INSET = 3
const MIN_BAR = 6
const MIN_SEGMENT = 2
const MIN_ON_HOLD = 8
const TICK_SPACING = 90
const TICK_LABEL_ROOM = 40
const DAY_TICK_LABEL_ROOM = 84
const NOW_FLAG_ROOM = 88
const TICK_MINUTES = [1, 5, 10, 15, 30, 60, 120, 180, 360, 720, 1440]
const DAY = 1440
const labelWidth = (name: string) => name.length * 7.4 + 20

export function parseTime(iso: string): number {
  const local = iso.trim().replace(/(Z|[+-]\d{2}:?\d{2})$/, '')
  const [date, time = '00:00'] = local.split(/[T ]/)
  const [y, mo, d] = date.split('-').map(Number)
  const [h, mi, s = 0] = time.split(':').map(Number)
  return Date.UTC(y, mo - 1, d, h, mi) / 60_000 + s / 60
}

const WEEKDAYS = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat']
const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec']
const toDate = (min: number) => new Date(Math.round(min * 60_000))
const twoDigits = (value: number) => String(value).padStart(2, '0')

export function formatClock(min: number): string {
  const date = toDate(min)
  return `${twoDigits(date.getUTCHours())}:${twoDigits(date.getUTCMinutes())}`
}

const formatShortDate = (min: number) => {
  const date = toDate(min)
  return `${MONTHS[date.getUTCMonth()]} ${date.getUTCDate()}`
}

export const formatDate = (min: number) => `${WEEKDAYS[toDate(min).getUTCDay()]}, ${formatShortDate(min)}`
const dayOf = (min: number) => Math.floor(min / DAY)

export function formatDuration(minutes: number): string {
  const total = Math.floor(minutes + 1e-6)
  if (total < 1) return 'under a minute'
  const d = Math.floor(total / DAY)
  const h = Math.floor((total % DAY) / 60)
  const m = total % 60
  if (d) return h ? `${d} d ${h} h` : `${d} d`
  if (h) return m ? `${h} h ${m} min` : `${h} h`
  return `${m} min`
}

export function layoutGantt(
  lanes: GanttLane[],
  tasks: GanttTask[],
  m: Metrics,
  now?: string,
  gaps: GanttGap[] = [],
) {
  const pxPerMinute = m.slotWidth / m.slotMinutes
  const tickMinutes = TICK_MINUTES.find((i) => i * pxPerMinute >= TICK_SPACING) ?? DAY

  const known = tasks.filter((t) => lanes.some((l) => l.id === t.laneId))
  const idle = gaps.map((g) => ({ from: parseTime(g.start), to: parseTime(g.end), reason: g.reason }))
  const times = [
    ...known.flatMap((t) => [t.start, t.end, ...(t.segments ?? []).flatMap((s) => [s.start, s.end])].map(parseTime)),
    ...idle.flatMap((g) => [g.from, g.to]),
  ]
  if (now) times.push(parseTime(now))
  const anchor = times.length ? Math.min(...times) : parseTime(new Date().toISOString().slice(0, 16))
  const first = Math.floor(anchor / tickMinutes) * tickMinutes
  let last = Math.ceil((times.length ? Math.max(...times) : anchor) / tickMinutes) * tickMinutes
  if (last <= first) last = first + tickMinutes

  const pieces: Piece[] = []
  const placedGaps: PlacedGap[] = []
  let cursor = first
  let offset = 0
  const addPiece = (to: number, width: number) => {
    const piece = { from: cursor, to, x: offset, width }
    cursor = to
    offset += width
    return piece
  }
  for (const gap of idle.sort((a, b) => a.from - b.from)) {
    const from = Math.max(gap.from, cursor)
    if (gap.to <= from) continue
    if (from > cursor) pieces.push(addPiece(from, (from - cursor) * pxPerMinute))
    const piece = addPiece(gap.to, m.gapWidth)
    pieces.push(piece)
    placedGaps.push({ ...piece, reason: gap.reason, duration: formatDuration(piece.to - piece.from) })
  }
  if (last > cursor) pieces.push(addPiece(last, (last - cursor) * pxPerMinute))

  const x = (t: number) => {
    const piece = pieces.find((p) => t <= p.to) ?? pieces[pieces.length - 1]
    const within = Math.min(Math.max(t, piece.from), piece.to) - piece.from
    return piece.x + (within / (piece.to - piece.from)) * piece.width
  }
  const timeWidth = offset
  const isGap = (p: Piece) => placedGaps.some((g) => g.x === p.x)
  const linear = pieces.filter((p) => !isGap(p))

  const placed = new Map<string, PlacedTask>()
  const placedLanes: PlacedLane[] = []
  let y = 0

  for (const lane of lanes) {
    const own = known
      .filter((t) => t.laneId === lane.id)
      .map((task) => {
        const s = parseTime(task.start)
        const e = Math.max(s, parseTime(task.end))
        const segments = task.segments?.map((g) => {
          const from = parseTime(g.start)
          return { kind: g.kind, from, to: Math.max(from, parseTime(g.end)) }
        })
        const from = Math.min(s, ...(segments ?? []).map((g) => g.from))
        const to = Math.max(e, ...(segments ?? []).map((g) => g.to))
        return { task, s, e, from, to, segments }
      })
      .sort((a, b) => a.from - b.from || a.to - b.to)

    const rowEnds: number[] = []
    const laneTasks: PlacedTask[] = []
    for (const { task, s, e, from, to, segments } of own) {
      const left = x(from)
      const barX = left + INSET
      const width = Math.max(MIN_BAR, x(to) - left - INSET * 2)
      const right = Math.max(x(to), barX + width + INSET)
      let row = rowEnds.findIndex((end) => end <= left + 0.01)
      if (row === -1) row = rowEnds.push(right) - 1
      else rowEnds[row] = right

      const covering = placedGaps.find((g) => g.x < barX + width && g.x + g.width > barX)
      const labelRoom = covering ? Math.max(0, covering.x - barX) : width
      const label = segments ? 'none' : labelWidth(task.name) <= labelRoom ? 'inside' : labelRoom >= 56 ? 'truncated' : 'none'

      const item: PlacedTask = {
        task,
        start: s,
        end: e,
        x: barX,
        width,
        y: y + row * m.rowHeight + (m.rowHeight - m.barHeight) / 2,
        label,
        labelRoom,
        segments:
          segments?.map((g) => {
            const minimum = g.kind === 'on-hold' ? MIN_ON_HOLD : MIN_SEGMENT
            const start = Math.min(Math.max(x(g.from), barX), barX + width - Math.min(minimum, width))
            const end = Math.min(Math.max(x(g.to), start + minimum), barX + width)
            return { kind: g.kind, start: g.from, end: g.to, x: start - barX, width: end - start }
          }) ?? null,
      }
      placed.set(task.id, item)
      laneTasks.push(item)
    }
    const height = Math.max(1, rowEnds.length) * m.rowHeight
    placedLanes.push({ lane, y, height, tasks: laneTasks })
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
  for (const piece of linear) {
    for (let t = piece.from; t < piece.to; t = (dayOf(t) + 1) * DAY) {
      const label = formatDate(t)
      if (days.at(-1)?.label !== label) days.push({ label, x: days.length ? x(t) : 0, width: 0 })
    }
  }

  const nowAt = now ? parseTime(now) : null
  const placedNow = nowAt === null ? null : { x: x(nowAt), label: formatClock(nowAt) }
  const width = Math.max(timeWidth, placedNow ? placedNow.x + NOW_FLAG_ROOM : 0)
  days.forEach((day, i) => (day.width = (days[i + 1]?.x ?? width) - day.x))

  const ticks: Tick[] = []
  const lines: number[] = []
  let labelledDay = dayOf(first)
  for (const piece of linear) {
    const at: number[] = []
    for (let t = Math.ceil(piece.from / tickMinutes) * tickMinutes; t < piece.to; t += tickMinutes) {
      at.push(t)
      lines.push(x(t))
    }
    if (at[0] !== piece.from && (!at.length || (at[0] - piece.from) * pxPerMinute > TICK_SPACING)) at.unshift(piece.from)
    for (const t of at) {
      const tickX = x(t)
      const changed = dayOf(t) !== labelledDay
      if (piece.x + piece.width - tickX < (changed ? DAY_TICK_LABEL_ROOM : TICK_LABEL_ROOM)) continue
      labelledDay = dayOf(t)
      ticks.push({ x: tickX, label: changed ? `${formatShortDate(t)} ${formatClock(t)}` : formatClock(t) })
    }
  }

  const timeAt = (position: number, edge: 'start' | 'end') => {
    const piece = pieces.find((p) => position <= p.x + p.width) ?? pieces[pieces.length - 1]
    const t = isGap(piece)
      ? edge === 'start'
        ? piece.to
        : piece.from
      : piece.from + Math.max(0, position - piece.x) / pxPerMinute
    return dayOf(t) === dayOf(first) ? formatClock(t) : `${formatShortDate(t)} ${formatClock(t)}`
  }

  return {
    days,
    ticks,
    lines,
    linear,
    gaps: placedGaps,
    lanes: placedLanes,
    tasks: [...placed.values()],
    links,
    width,
    timeWidth,
    height: y,
    pxPerMinute,
    hourWidth: 60 * pxPerMinute,
    now: placedNow,
    timeAt,
  }
}

export type GanttLayout = ReturnType<typeof layoutGantt>

export const segmentLabel: Record<GanttSegmentKind, string> = {
  working: 'Working',
  'needs-you': 'Needs you',
  'on-hold': 'On hold',
}

export function summarizeSegments(segments: PlacedSegment[], labels = segmentLabel): string[] {
  return (Object.keys(labels) as GanttSegmentKind[]).flatMap((kind) => {
    const own = segments.filter((s) => s.kind === kind)
    if (!own.length) return []
    return `${labels[kind]} ${formatDuration(own.reduce((sum, s) => sum + s.end - s.start, 0))}`
  })
}

const clamp = (value: number, max: number) => Math.max(0, Math.min(max, value))

export function planScroll(total: number, windowWidth: number, rowsOverflow: number) {
  const last = Math.max(0, total - (windowWidth * 11) / 12)
  return { last, rowsOverflow, length: Math.max(last, rowsOverflow) }
}

export type ScrollPlan = ReturnType<typeof planScroll>

export function atScroll({ last, rowsOverflow, length }: ScrollPlan, scrolled: number) {
  const progress = length ? clamp(scrolled, length) / length : 0
  return { start: progress * last, rowsOffset: progress * rowsOverflow }
}

export const scrollForStart = ({ last, length }: ScrollPlan, start: number) =>
  last ? (clamp(start, last) / last) * length : 0

export const scrollForRowsOffset = ({ rowsOverflow, length }: ScrollPlan, offset: number) =>
  rowsOverflow ? (clamp(offset, rowsOverflow) / rowsOverflow) * length : 0

export function routeLink(from: PlacedTask, to: PlacedTask, m: Metrics): string {
  const x1 = from.x + from.width
  const y1 = from.y + m.barHeight / 2
  const x2 = to.x - 1
  const y2 = to.y + m.barHeight / 2

  if (Math.abs(y1 - y2) < 1 && x2 >= x1) return `M${x1} ${y1} H${x2}`

  let pts: [number, number][]
  if (x2 >= x1) {
    const xm = x1 + Math.min(10, (x2 - x1) / 2)
    pts = [[x1, y1], [xm, y1], [xm, y2], [x2, y2]]
  } else {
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
