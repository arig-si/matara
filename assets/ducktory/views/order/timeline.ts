import { patch } from '../shared/links'
import type { GanttGap, GanttLane, GanttSegment, GanttSegmentKind, GanttTask } from '../../design-system'

interface Interval {
  from: number
  to: number | null
}

export interface TimelineItem {
  id: string
  title: string
  station: string | null
  root: boolean
  blocked: boolean
  startedAt: number
  endedAt: number | null
  pausedAt: number | null
  blockedAt: number | null
  inWork: Interval[] | null
  working: Interval[]
  needsYou: Interval[]
  blocks: Interval[]
}

export interface OrderTimelineProps {
  startedAt: number
  now: number | null
  rootStates: (Interval & { state: string })[]
  items: TimelineItem[]
}

type Span = [from: number, to: number]

const SHORTEST_GAP = 10 * 60_000

const at = (ms: number) => new Date(ms).toISOString().slice(0, -1)

const until = (intervals: Interval[], end: number): Span[] => intervals.map(({ from, to }) => [from, to ?? end])

function workSpans(item: TimelineItem, end: number): Span[] {
  const working = until(item.working, end)
  if (!item.inWork) return working
  const inWork = until(item.inWork, end)
  return working.flatMap(([from, to]) =>
    inWork
      .map(([start, stop]): Span => [Math.max(from, start), Math.min(to, stop)])
      .filter(([start, stop]) => stop > start),
  )
}

function spansOf(item: TimelineItem, end: number): Record<GanttSegmentKind, Span[]> {
  return {
    working: workSpans(item, end),
    'needs-you': until(item.needsYou, end),
    'on-hold': until(item.blocks, end),
  }
}

function merged(spans: Span[]): Span[] {
  const result: Span[] = []
  for (const [from, to] of [...spans].sort((a, b) => a[0] - b[0] || a[1] - b[1])) {
    const last = result.at(-1)
    if (last && from <= last[1]) last[1] = Math.max(last[1], to)
    else result.push([from, to])
  }
  return result
}

function reasonAt(rootStates: OrderTimelineProps['rootStates'], time: number): string {
  const state = rootStates.find((s) => s.from <= time && time <= (s.to ?? time))?.state
  if (state === 'in_handoff') return 'waiting for the Floor to commit'
  if (state === 'paused') return 'paused, out of budget'
  if (state === 'in_review') return 'delivered, waiting for you'
  return 'nothing running'
}

function idleGaps(timeline: OrderTimelineProps, active: Span[], end: number): GanttGap[] {
  if (!active.length) return []
  const edges = [timeline.startedAt, ...merged(active).flat(), end]
  const gaps: GanttGap[] = []
  for (let i = 0; i + 1 < edges.length; i += 2) {
    const [from, to] = [edges[i], edges[i + 1]]
    if (to - from >= SHORTEST_GAP) gaps.push({ start: at(from), end: at(to), reason: reasonAt(timeline.rootStates, (from + to) / 2) })
  }
  return gaps
}

export function timelineChart(timeline: OrderTimelineProps, orderHref: string, selectedId: string | null = null) {
  const last = Math.max(
    timeline.startedAt,
    ...timeline.items.flatMap((item) => [item.endedAt, ...item.working.map((w) => w.to)].map((t) => t ?? 0)),
  )
  const end = timeline.now === null ? last : Math.max(timeline.now, last)

  const lanes: GanttLane[] = []
  const tasks: GanttTask[] = []
  const active: Span[] = []

  for (const item of timeline.items) {
    const name = item.root ? (item.station ?? item.title) : item.title
    lanes.push({
      id: item.id,
      name,
      detail: item.root ? undefined : (item.station ?? undefined),
      mark: item.blocked ? 'Blocked' : undefined,
      link: patch(`${orderHref}?item=${item.id}`, selectedId ? 'replace' : 'push'),
      selected: item.id === selectedId,
    })

    const spans = spansOf(item, end)
    const own = Object.values(spans).flat()
    active.push(...own)

    const shown = spans.working.length > 0 || item.endedAt !== null
    if (!shown && !own.length) continue

    const segments: GanttSegment[] = (Object.keys(spans) as GanttSegmentKind[]).flatMap((kind) =>
      spans[kind].map(([from, to]) => ({ kind, start: at(from), end: at(to) })),
    )
    const start = shown ? item.startedAt : Math.min(...own.map(([from]) => from))
    const stop = shown
      ? (item.endedAt ?? item.pausedAt ?? item.blockedAt ?? end)
      : Math.max(...own.map(([, to]) => to))

    tasks.push({ id: item.id, laneId: item.id, name, start: at(start), end: at(stop), segments })
  }

  return { lanes, tasks, gaps: idleGaps(timeline, active, end), now: timeline.now === null ? undefined : at(timeline.now) }
}
