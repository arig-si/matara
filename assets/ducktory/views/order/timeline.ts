import { patch } from '../shared/links'
import type { GanttBar, GanttPart, GanttWorker } from '../../design-system'

export interface TimelinePart {
  id: string
  key: string
  title: string
  state: 'planned' | 'started' | 'done' | 'cancelled'
  dependsOn: string[]
  startedAt: number | null
  endedAt: number | null
  detail?: string | null
}

export interface TimelineItem {
  id: string
  parentId: string | null
  partId: string | null
  title: string
  stationId: string
  station: string
  createdAt: number
  endedAt: number | null
  turns: { from: number; to: number | null }[]
  parts: TimelinePart[]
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

export function timelineChart({ now, items }: OrderTimelineProps, orderHref: string | null, selectedId: string | null = null) {
  const start = Math.min(...items.map((item) => item.createdAt))
  const end = now ?? Math.max(...items.map((item) => item.endedAt ?? item.createdAt))
  const turns = new Map(items.map((item) => [item.id, turnSpans(item, item.endedAt ?? end)]))
  const idle = idleSpans([...turns.values()].flat(), start, end)

  const partIds = new Set(items.flatMap((item) => item.parts.map((part) => part.id)))
  const contributes = ({ partId }: TimelineItem) => partId !== null && partIds.has(partId)

  const barOf = (item: TimelineItem): GanttBar => ({
    id: item.id,
    name: item.title,
    start: at(item.createdAt),
    end: item.endedAt === null ? undefined : at(item.endedAt),
    working: turns.get(item.id)!.map(([from, to]) => ({ start: at(from), end: at(to) })),
    link: orderHref === null ? undefined : patch(`${orderHref}?item=${item.id}`, selectedId ? 'replace' : 'push'),
    selected: item.id === selectedId,
  })

  const workersOf = (placed: TimelineItem[], under: string): GanttWorker[] =>
    [...new Set(placed.map((item) => item.stationId))].map((stationId) => {
      const own = placed.filter((item) => item.stationId === stationId)
      const id = `${under}/${stationId}`
      const ownIds = new Set<string | null>(own.map((item) => item.id))
      return {
        id,
        name: own[0].station,
        bars: own.map(barOf),
        parts: own.flatMap(partsOf),
        workers: workersOf(
          items.filter((item) => ownIds.has(item.parentId) && !contributes(item)),
          id,
        ),
      }
    })

  const partsOf = ({ parts }: TimelineItem): GanttPart[] =>
    parts.map((part) => {
      const shared = {
        id: part.id,
        title: part.title,
        detail: part.detail ?? undefined,
        after: parts.filter((other) => part.dependsOn.includes(other.key)).map((other) => other.id),
        workers: workersOf(
          items.filter((item) => item.partId === part.id),
          part.id,
        ),
      }
      if (part.state === 'planned') return { ...shared, state: part.state }
      if (part.state === 'started') return { ...shared, state: part.state, start: at(part.startedAt!) }
      return { ...shared, state: part.state, start: at(part.startedAt!), end: at(part.endedAt!) }
    })

  return {
    workers: workersOf(
      items.filter((item) => item.parentId === null),
      'order',
    ),
    gaps: idle.map(([from, to]) => ({ start: at(from), end: at(to) })),
    slotMinutes: slotMinutesFor(start, end, idle),
    now: now === null ? undefined : at(now),
  }
}
