import type { GanttGap, GanttLane, GanttTask } from '../design-system'

const link = (id: string) => ({ href: `#item-${id}` })

export const workLanes: GanttLane[] = [
  { id: 'reopen', name: 'Pond Keeper', link: link('reopen') },
  { id: 'survey', name: 'Survey the pond bed', detail: 'Surveyor', link: link('survey') },
  { id: 'liner', name: 'Replace the torn liner', detail: 'Builder', link: link('liner'), selected: true },
  { id: 'pump', name: 'Order a new pump', detail: 'Buyer', mark: 'Blocked', link: link('pump') },
  { id: 'signs', name: 'Paint the opening signs', detail: 'Painter', link: link('signs') },
]

export const workTasks: GanttTask[] = [
  {
    id: 'reopen',
    laneId: 'reopen',
    name: 'Reopen the pond',
    start: '2026-12-16T21:40:05',
    end: '2026-12-17T08:19:30',
    segments: [
      { kind: 'working', start: '2026-12-16T21:40:05', end: '2026-12-16T21:43:12' },
      { kind: 'needs-you', start: '2026-12-16T21:52:00', end: '2026-12-16T21:58:40' },
      { kind: 'working', start: '2026-12-17T08:12:00', end: '2026-12-17T08:19:30' },
    ],
  },
  {
    id: 'survey',
    laneId: 'survey',
    name: 'Survey the pond bed',
    start: '2026-12-16T21:43:12',
    end: '2026-12-16T21:52:00',
    segments: [{ kind: 'working', start: '2026-12-16T21:43:12', end: '2026-12-16T21:52:00' }],
  },
  {
    id: 'liner',
    laneId: 'liner',
    name: 'Replace the torn liner',
    start: '2026-12-16T21:45:30',
    end: '2026-12-17T08:19:30',
    segments: [
      { kind: 'working', start: '2026-12-16T21:45:30', end: '2026-12-16T21:58:40' },
      { kind: 'working', start: '2026-12-17T08:12:00', end: '2026-12-17T08:19:30' },
    ],
  },
  {
    id: 'pump',
    laneId: 'pump',
    name: 'Order a new pump',
    start: '2026-12-16T21:46:00',
    end: '2026-12-16T21:49:20',
    segments: [
      { kind: 'working', start: '2026-12-16T21:46:00', end: '2026-12-16T21:49:20' },
      { kind: 'on-hold', start: '2026-12-16T21:49:20', end: '2026-12-16T21:58:40' },
      { kind: 'on-hold', start: '2026-12-17T08:12:00', end: '2026-12-17T08:19:30' },
    ],
  },
  {
    id: 'signs',
    laneId: 'signs',
    name: 'Paint the opening signs',
    start: '2026-12-17T08:13:10',
    end: '2026-12-17T08:19:30',
    segments: [{ kind: 'working', start: '2026-12-17T08:13:10', end: '2026-12-17T08:19:30' }],
  },
]

export const workGaps: GanttGap[] = [
  { start: '2026-12-16T21:58:40', end: '2026-12-17T08:12:00', reason: 'paused, out of budget' },
]

export const workNow = '2026-12-17T08:19:30'
