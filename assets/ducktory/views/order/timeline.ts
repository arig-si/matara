import { patch } from '../shared/links'
import type { GanttGap, GanttLane, GanttTask } from '../../design-system'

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

const SHORTEST_GAP = 10 * 60_000

const at = (ms: number) => new Date(ms).toISOString().slice(0, -1)

const turnSpans = (item: TimelineItem, end: number): Span[] =>
  item.turns.filter(({ from }) => from < end).map(({ from, to }) => [from, Math.min(to ?? end, end)])

function idleGaps(turns: Span[], start: number, end: number): GanttGap[] {
  const gaps: GanttGap[] = []
  let idleFrom = start
  for (const [from, to] of [...turns.sort((a, b) => a[0] - b[0]), [end, end]]) {
    if (from - idleFrom >= SHORTEST_GAP) gaps.push({ start: at(idleFrom), end: at(from), reason: '' })
    idleFrom = Math.max(idleFrom, to)
  }
  return gaps
}

export function timelineChart({ now, items }: OrderTimelineProps, orderHref: string, selectedId: string | null = null) {
  const start = Math.min(...items.map((item) => item.createdAt))
  const end = now ?? Math.max(...items.map((item) => item.endedAt ?? item.createdAt))
  const turns = new Map(items.map((item) => [item.id, turnSpans(item, item.endedAt ?? end)]))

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
    gaps: idleGaps([...turns.values()].flat(), start, end),
    now: now === null ? undefined : at(now),
  }
}
