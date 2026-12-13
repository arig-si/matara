<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import OrderSummary, { type OrderSummaryProps } from './OrderSummary.svelte'

  interface Props {
    order: OrderSummaryProps
    dialog: 'cancel' | 'budget' | null
    error: string | null
    live?: Live
  }

  let { order, dialog, error, live }: Props = $props()
</script>

<OrderSummary
  {order}
  {dialog}
  {error}
  onOpenDialog={(name) => live?.pushEvent('open_dialog', { name })}
  onCloseDialog={() => live?.pushEvent('close_dialog', {})}
  onClearError={() => live?.pushEvent('clear_error', {})}
  onCancelOrder={(reason) => reply(live, 'cancel_work_order', { reason })}
  onChangeBudget={(budget) => reply(live, 'change_budget', { budget })}
/>
