import { atScroll, layoutGantt, planScroll, scrollForStart } from '../../../assets/ducktory/design-system/organisms/gantt/layout.ts'
import { timelineChart } from '../../../assets/ducktory/views/order/timeline.ts'

const metrics = { slotMinutes: 5, slotWidth: 100, rowHeight: 44, barHeight: 30, gapWidth: 72 }

const layout = (lanes, tasks, now, gaps) => layoutGantt(lanes, tasks, metrics, now ?? undefined, gaps)

globalThis.scroll = (total, overflow, scrolled) => {
  const plan = planScroll(total, 300, overflow)
  const at = atScroll(plan, scrolled)
  return JSON.stringify({ ...plan, ...at, back: scrollForStart(plan, at.start) })
}

globalThis.chart = (timeline) => JSON.stringify(timelineChart(timeline, '/orders/o1'))
globalThis.layout = (lanes, tasks, now, gaps) => JSON.stringify(layout(lanes, tasks, now, gaps))
globalThis.timeAt = (lanes, tasks, gaps, position, edge) => layout(lanes, tasks, null, gaps).timeAt(position, edge)
