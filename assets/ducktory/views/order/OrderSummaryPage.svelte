<script lang="ts">
  import { useLiveNavigation, type Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import OrderSummary, { type OrderSummaryProps } from './OrderSummary.svelte'
  import type { OrderTimelineProps } from './timeline'
  import type { WorkItemProps } from './WorkItemDrawer.svelte'
  import type { OutcomeProps } from './Outcome.svelte'
  import type { RequestProps } from './Request.svelte'

  interface Props {
    order: OrderSummaryProps
    timeline: OrderTimelineProps | null
    outcome: OutcomeProps
    request: RequestProps
    item: WorkItemProps | null
    dialog: 'cancel' | 'budget' | null
    error: string | null
    live?: Live
  }

  let { order, timeline, outcome, request, item, dialog, error, live }: Props = $props()

  const { patch } = useLiveNavigation()
</script>

<OrderSummary
  {order}
  {timeline}
  {outcome}
  {request}
  {item}
  {dialog}
  {error}
  onOpenDialog={(name) => live?.pushEvent('open_dialog', { name })}
  onCloseDialog={() => live?.pushEvent('close_dialog', {})}
  onClearError={() => live?.pushEvent('clear_error', {})}
  onCancelOrder={(reason) => reply(live, 'cancel_work_order', { reason })}
  onChangeBudget={(budget) => reply(live, 'change_budget', { budget })}
  onCloseItem={() => patch(order.href)}
/>
