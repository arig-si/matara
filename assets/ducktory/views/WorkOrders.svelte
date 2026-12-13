<script lang="ts" module>
  export type WorkOrderStatus = 'open' | 'in_progress' | 'done' | 'cancelled'

  export interface WorkOrder {
    id: string
    name: string
    assignee: string
    status: WorkOrderStatus
  }
</script>

<script lang="ts">
  import {
    Badge,
    Button,
    Card,
    CardDescription,
    CardHeader,
    CardTitle,
    Menu,
    MenuContent,
    MenuItem,
    MenuTrigger,
    buttonVariants,
    type BadgeVariant,
  } from '../design-system'
  import { EllipsisIcon } from '@lucide/svelte'

  interface Props {
    workOrders: WorkOrder[]
    onCancel: (id: string) => void
    onComplete: (id: string) => void
  }

  let { workOrders, onCancel, onComplete }: Props = $props()

  const statusBadge: Record<WorkOrderStatus, { label: string; variant: BadgeVariant }> = {
    open: { label: 'Open', variant: 'neutral' },
    in_progress: { label: 'In progress', variant: 'brand' },
    done: { label: 'Done', variant: 'success' },
    cancelled: { label: 'Cancelled', variant: 'destructive' },
  }
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-3">
  {#each workOrders as order (order.id)}
    {@const status = statusBadge[order.status]}
    {@const active = order.status === 'open' || order.status === 'in_progress'}
    <Card class="flex-row flex-wrap items-center gap-x-4 gap-y-3 bg-background p-4">
      <CardHeader class="min-w-0 flex-1 basis-44 gap-0.5">
        <CardTitle class="truncate text-base">{order.name}</CardTitle>
        <CardDescription>{order.id} · {order.assignee}</CardDescription>
      </CardHeader>
      <div class="flex items-center gap-2">
        <Badge variant={status.variant}>{status.label}</Badge>
        {#if active}
          <Button size="sm" onclick={() => onComplete(order.id)}>Complete</Button>
          <Menu>
            <MenuTrigger aria-label="More actions for {order.name}" class={buttonVariants({ variant: 'ghost', size: 'icon-sm' })}>
              <EllipsisIcon />
            </MenuTrigger>
            <MenuContent>
              <MenuItem value="cancel" onSelect={() => onCancel(order.id)}>Cancel order</MenuItem>
            </MenuContent>
          </Menu>
        {/if}
      </div>
    </Card>
  {/each}
</div>
