<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import OrderSummary, { type OrderSummaryProps } from './OrderSummary.svelte'
  import type { OrderTimelineProps } from './timeline'

  interface Props {
    order: OrderSummaryProps
    timeline: OrderTimelineProps | null
    dialog: 'cancel' | 'budget' | null
    error: string | null
    live?: Live
  }

  let { order, timeline, dialog, error, live }: Props = $props()
</script>

<OrderSummary
  {order}
  {timeline}
  {dialog}
  {error}
  onOpenDialog={(name) => live?.pushEvent('open_dialog', { name })}
  onCloseDialog={() => live?.pushEvent('close_dialog', {})}
  onClearError={() => live?.pushEvent('clear_error', {})}
  onCancelOrder={(reason) => reply(live, 'cancel_work_order', { reason })}
  onChangeBudget={(budget) => reply(live, 'change_budget', { budget })}
/>
