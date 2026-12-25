import { patch } from '../shared/links'
import type { GanttLane, GanttTask } from '../../design-system'

export interface TimelineItem {
  id: string
  parentId: string | null
  title: string
  station: string | null
  createdAt: number
  endedAt: number | null
  turns: { from: number; to: number | null }[]
}

export interface OrderTimelineProps {
  now: number | null
  items: TimelineItem[]
}

type Span = [from: number, to: number]

const MINUTE = 60_000
const SHORTEST_GAP = 10 * MINUTE
const SLOT_MINUTES = [1, 2, 5]
const SLOTS_IN_CARD = 4.5

const at = (ms: number) => new Date(ms).toISOString().slice(0, -1)

const turnSpans = (item: TimelineItem, end: number): Span[] =>
  item.turns.filter(({ from }) => from < end).map(({ from, to }) => [from, Math.min(to ?? end, end)])

function idleSpans(turns: Span[], start: number, end: number): Span[] {
  const idle: Span[] = []
  let idleFrom = start
  for (const [from, to] of [...turns.sort((a, b) => a[0] - b[0]), [end, end]]) {
    if (from - idleFrom >= SHORTEST_GAP) idle.push([idleFrom, from])
    idleFrom = Math.max(idleFrom, to)
  }
  return idle
}

function slotMinutesFor(start: number, end: number, idle: Span[]): number {
  const folded = idle.reduce((sum, [from, to]) => sum + to - from, 0)
  const fits = (minutes: number) => {
    const slot = minutes * MINUTE
    const firstTick = Math.floor(start / slot) * slot
    return (end - firstTick - folded) / slot + idle.length <= SLOTS_IN_CARD
  }
  return SLOT_MINUTES.find(fits) ?? SLOT_MINUTES.at(-1)!
}

export function timelineChart({ now, items }: OrderTimelineProps, orderHref: string, selectedId: string | null = null) {
  const start = Math.min(...items.map((item) => item.createdAt))
  const end = now ?? Math.max(...items.map((item) => item.endedAt ?? item.createdAt))
  const turns = new Map(items.map((item) => [item.id, turnSpans(item, item.endedAt ?? end)]))
  const idle = idleSpans([...turns.values()].flat(), start, end)

  const lanesUnder = (parentId: string | null): GanttLane[] =>
    items
      .filter((item) => item.parentId === parentId)
      .map((item) => ({
        id: item.id,
        name: item.title,
        detail: item.station ?? undefined,
        link: patch(`${orderHref}?item=${item.id}`, selectedId ? 'replace' : 'push'),
        selected: item.id === selectedId,
        rows: lanesUnder(item.id),
      }))

  const tasks: GanttTask[] = items.map((item) => ({
    id: item.id,
    laneId: item.id,
    name: item.title,
    start: at(item.createdAt),
    end: at(item.endedAt ?? end),
    status: item.endedAt === null ? 'doing' : 'done',
    segments: turns.get(item.id)!.map(([from, to]) => ({ kind: 'working', start: at(from), end: at(to) })),
  }))

  return {
    lanes: lanesUnder(null),
    tasks,
    gaps: idle.map(([from, to]) => ({ start: at(from), end: at(to), reason: '' })),
    slotMinutes: slotMinutesFor(start, end, idle),
    now: now === null ? undefined : at(now),
  }
}
