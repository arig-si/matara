<script lang="ts" module>
  import type { BadgeVariant } from '../../design-system'

  export type OrderState =
    | 'in_handoff'
    | 'in_work'
    | 'in_review'
    | 'accepted'
    | 'cancelled'
    | 'blocked'
    | 'paused'
    | 'pushed_back'

  export const orderStates: Record<OrderState, { label: string; variant: BadgeVariant }> = {
    in_handoff: { label: 'In handoff', variant: 'outline' },
    in_work: { label: 'In work', variant: 'ink' },
    in_review: { label: 'Returned, being reviewed', variant: 'brand' },
    accepted: { label: 'Accepted', variant: 'success' },
    cancelled: { label: 'Cancelled', variant: 'neutral' },
    blocked: { label: 'Blocked', variant: 'warning' },
    paused: { label: 'Paused', variant: 'warning' },
    pushed_back: { label: 'Pushed back', variant: 'warning' },
  }
</script>

<script lang="ts">
  import { Badge } from '../../design-system'

  let { state }: { state: OrderState } = $props()
</script>

<Badge variant={orderStates[state].variant}>{orderStates[state].label}</Badge>
