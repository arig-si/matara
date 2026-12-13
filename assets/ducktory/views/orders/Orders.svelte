<script lang="ts" module>
  import type { OrderState } from './StateBadge.svelte'

  export interface Moment {
    datetime: string
    label: string
    exact: string
  }

  export interface Order {
    id: string
    href: string
    title: string
    floorName: string
    state: OrderState
    section: 'needs-you' | 'other-open' | 'ended'
    askCount: number
    approvalCount: number
    created: Moment | null
    ended: Moment | null
    spent: string
    budget: string
  }
</script>

<script lang="ts">
  import {
    Button,
    EmptyState,
    Page,
    PageHeader,
    Table,
    TableBody,
    TableCell,
    TableHead,
    TableHeaderCell,
    TableRow,
    TableSectionRow,
    Timestamp,
    cn,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import { navigate } from '../shared/links'
  import StateBadge, { orderStates } from './StateBadge.svelte'

  interface Props {
    orders: Order[]
    more: boolean
    onLoadMore: () => void
  }

  let { orders, more, onLoadMore }: Props = $props()

  keepFocus(() => orders.map((order) => `${order.section}:${order.id}`).join())

  const labels = { 'needs-you': 'Needs you', 'other-open': 'Other open', ended: 'Ended' } as const

  const sections = $derived(
    (Object.keys(labels) as (keyof typeof labels)[])
      .map((key) => ({ key, label: labels[key], orders: orders.filter((order) => order.section === key) }))
      .filter((section) => section.orders.length > 0),
  )

  const waiting = (count: number, one: string, many: string) => `Needs you · ${count} ${count === 1 ? one : many}`
</script>

<Page width="wide">
  {#snippet header()}
    <PageHeader title="Work Orders" />
  {/snippet}

  {#if orders.length === 0}
    <EmptyState title="No Work Orders yet">
      <p>Submit your first Work Order from the command line with <code class="font-mono">matara wo create &lt;file&gt;</code>.</p>
      <p class="mt-2">
        <a class="font-semibold underline decoration-brand decoration-2 underline-offset-4" href="https://arig-si.github.io/getting-started/quickstart/#5-create-a-work-order">
          Create a Work Order in the Ducktory quickstart
        </a>
      </p>
    </EmptyState>
  {:else}
    <Table label="Work Orders" class="min-w-3xl">
      <TableHead>
        <TableRow>
          <TableHeaderCell class="w-[36%]">Work Order</TableHeaderCell>
          <TableHeaderCell class="w-[16%]">Floor</TableHeaderCell>
          <TableHeaderCell>State</TableHeaderCell>
          <TableHeaderCell>Submitted</TableHeaderCell>
          <TableHeaderCell>Ended</TableHeaderCell>
          <TableHeaderCell align="right" class="whitespace-nowrap">Spend / Budget</TableHeaderCell>
        </TableRow>
      </TableHead>
      <TableBody>
        {#each sections as section (section.key)}
          <TableSectionRow columns={6}>
            <span class={section.key === 'needs-you' ? 'text-brand-strong' : 'text-muted-foreground'}>{section.label}</span>
          </TableSectionRow>
          {#each section.orders as order (order.id)}
            <TableRow class={cn(order.section === 'ended' && 'text-muted-foreground')}>
              <TableCell class="wrap-break-word">
                <a {...navigate(order.href)} class={cn('underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink', order.section !== 'ended' && 'font-semibold')}>
                  {order.title}
                </a>
              </TableCell>
              <TableCell class="text-muted-foreground wrap-break-word">{order.floorName}</TableCell>
              <TableCell>
                {#if order.section === 'ended'}
                  {orderStates[order.state].label}
                {:else}
                  <StateBadge state={order.state} />
                {/if}
                {#if order.section === 'needs-you' && order.askCount > 0}
                  <div class="mt-1 text-sm whitespace-nowrap text-muted-foreground">{waiting(order.askCount, 'open Ask', 'open Asks')}</div>
                {/if}
                {#if order.section === 'needs-you' && order.approvalCount > 0}
                  <div class="mt-1 text-sm whitespace-nowrap text-muted-foreground">{waiting(order.approvalCount, 'approval waiting', 'approvals waiting')}</div>
                {/if}
              </TableCell>
              <TableCell class="whitespace-nowrap">
                {#if order.created}<Timestamp {...order.created} />{/if}
              </TableCell>
              <TableCell class="whitespace-nowrap">
                {#if order.ended}<Timestamp {...order.ended} />{/if}
              </TableCell>
              <TableCell align="right" class="whitespace-nowrap">{order.spent} / {order.budget}</TableCell>
            </TableRow>
          {/each}
        {/each}
      </TableBody>
    </Table>
  {/if}

  {#if more}
    <Button variant="outline" size="sm" class="self-start" onclick={onLoadMore}>Load more Work Orders</Button>
  {/if}
</Page>
