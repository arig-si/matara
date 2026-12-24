import { layoutGantt } from '../../../assets/ducktory/design-system/organisms/gantt/layout.ts'
import { timelineChart } from '../../../assets/ducktory/views/order/timeline.ts'

const metrics = { slotWidth: 100, rowHeight: 44, barHeight: 30, gapWidth: 72 }

const layout = (lanes, tasks, now, gaps, slotMinutes) =>
  layoutGantt(lanes, tasks, { ...metrics, slotMinutes }, now ?? undefined, gaps)

globalThis.chart = (timeline) => JSON.stringify(timelineChart(timeline, '/orders/o1'))
globalThis.layout = (...args) => JSON.stringify(layout(...args))
