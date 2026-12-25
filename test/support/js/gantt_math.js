import { layoutGantt } from '../../../assets/ducktory/design-system/organisms/gantt/layout.ts'
import { timelineChart } from '../../../assets/ducktory/views/order/timeline.ts'

const scale = { slotMinutes: 5, slotWidth: 100 }

globalThis.chart = (timeline) => JSON.stringify(timelineChart(timeline, '/orders/o1'))
globalThis.layout = (workers, now, gaps, toggled) =>
  JSON.stringify(layoutGantt(workers, scale, now ?? undefined, gaps, toggled))
