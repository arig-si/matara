import type { GanttLane, GanttTask } from '../design-system'
import { sixPostcards } from './six-postcards-run'
import { threePostcards } from './three-postcards-run'

export interface RunItem {
  title: string
  station: string
  created: string
  accepted: string
  turns: [start: string, end: string][]
  sent?: RunItem[]
}

const at = (clock: string) => `2026-12-24T${clock}`

const lane = (item: RunItem): GanttLane => ({
  id: item.title,
  name: item.title,
  detail: item.station,
  rows: item.sent?.map(lane),
})

function bar(item: RunItem, now: string): GanttTask {
  const base = { id: item.title, laneId: item.title, name: item.title, start: at(item.created) }
  if (item.created > now) return { ...base, end: at(item.accepted), status: 'todo', segments: [] }

  const open = item.accepted > now
  const end = open ? now : item.accepted
  return {
    ...base,
    end: at(end),
    status: open ? 'doing' : 'done',
    segments: item.turns
      .filter(([start]) => start < end)
      .map(([start, stop]) => ({ kind: 'working', start: at(start), end: at(stop < end ? stop : end) })),
  }
}

const bars = (item: RunItem, now: string): GanttTask[] => [
  bar(item, now),
  ...(item.sent ?? []).flatMap((sent) => bars(sent, now)),
]

const run = (item: RunItem, now: string) => ({ lanes: [lane(item)], tasks: bars(item, now), now: at(now) })

export const threePostcardsRun = run(threePostcards, '10:00:00')
export const sixPostcardsRun = run(sixPostcards, '09:40:00')
