import type { GanttLane, GanttTask } from '../design-system'

export const pondLanes: GanttLane[] = [
  { id: 'puddles', name: 'Puddles', mood: 'happy' },
  { id: 'waddles', name: 'Waddles' },
  { id: 'bill', name: 'Bill', mood: 'wink' },
  { id: 'quackers', name: 'Quackers', mood: 'sleepy' },
]

export const pondTasks: GanttTask[] = [
  { id: 'drain', laneId: 'puddles', name: 'Drain the pond', start: '2026-12-16T08:00', end: '2026-12-16T09:00', status: 'done' },
  { id: 'leak', laneId: 'puddles', name: 'Fix the leak', start: '2026-12-16T09:00', end: '2026-12-16T10:30', status: 'doing', dependsOn: ['drain'] },
  { id: 'refill', laneId: 'puddles', name: 'Refill the pond', start: '2026-12-16T11:15', end: '2026-12-16T12:30', dependsOn: ['leak', 'plant'] },
  { id: 'order', laneId: 'waddles', name: 'Order reeds', start: '2026-12-16T08:00', end: '2026-12-16T08:15', status: 'done' },
  { id: 'nests', laneId: 'waddles', name: 'Build nest boxes', start: '2026-12-16T08:30', end: '2026-12-16T11:00', status: 'doing' },
  { id: 'plant', laneId: 'waddles', name: 'Plant reeds', start: '2026-12-16T09:15', end: '2026-12-16T11:00', status: 'doing', dependsOn: ['order', 'drain'] },
  { id: 'design', laneId: 'bill', name: 'Design signs', start: '2026-12-16T08:00', end: '2026-12-16T09:30', status: 'done' },
  { id: 'paint', laneId: 'bill', name: 'Paint signs', start: '2026-12-16T09:30', end: '2026-12-16T11:00', dependsOn: ['design'] },
  { id: 'install', laneId: 'bill', name: 'Put up signs', start: '2026-12-16T12:00', end: '2026-12-16T13:00', dependsOn: ['paint', 'refill'] },
  { id: 'plan', laneId: 'quackers', name: 'Plan the reopening', start: '2026-12-16T08:45', end: '2026-12-16T10:00', status: 'doing' },
  { id: 'invites', laneId: 'quackers', name: 'Send invites', start: '2026-12-16T10:00', end: '2026-12-16T10:45', dependsOn: ['plan'] },
  { id: 'party', laneId: 'quackers', name: 'Reopening party', start: '2026-12-16T13:15', end: '2026-12-16T14:00', dependsOn: ['install', 'invites', 'nests'] },
]
