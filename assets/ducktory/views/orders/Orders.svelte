<script lang="ts" module>
  import type { Moment } from '../../design-system'
  import type { OrderState } from './StateBadge.svelte'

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
    TableRow,
    TableSection,
    Timestamp,
    cn,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import { navigate } from '../shared/links'
  import PromptForUserAgent from '../shared/PromptForUserAgent.svelte'
  import StateBadge, { orderStates } from './StateBadge.svelte'

  interface Props {
    orders: Order[]
    more: boolean
    onLoadMore: () => void
  }

  let { orders, more, onLoadMore }: Props = $props()

  const firstWorkOrderPrompt =
    'Help me submit my first ducktory.ai Work Order. Read about Ducktory at `https://ducktory.ai/llms.txt`. Use your memory and knowledge about me to guide me through the process.'

  keepFocus(() => orders.map((order) => `${order.section}:${order.id}`).join())

  const labels = { 'needs-you': 'Needs you', 'other-open': 'Other open', ended: 'Ended' } as const

  const sections = $derived(
    (Object.keys(labels) as (keyof typeof labels)[])
      .map((key) => ({ key, label: labels[key], orders: orders.filter((order) => order.section === key) }))
      .filter((section) => section.orders.length > 0),
  )

  const columns = [
    { label: 'Work Order', class: 'w-[36%]' },
    { label: 'Floor', class: 'w-[16%]' },
    { label: 'State' },
    { label: 'Submitted' },
    { label: 'Ended' },
    { label: 'Spend / Budget', align: 'right' as const, class: 'whitespace-nowrap' },
  ]

  const waiting = (count: number, one: string, many: string) => `Needs you · ${count} ${count === 1 ? one : many}`
</script>

<Page width="wide">
  {#snippet header()}
    <PageHeader title="Work Orders" />
  {/snippet}

  {#if orders.length === 0}
    <EmptyState title="No Work Orders yet">
      <PromptForUserAgent opening="Submit your first Work Order" prompt={firstWorkOrderPrompt} />
    </EmptyState>
  {:else}
    <Table label="Work Orders" {columns} class="min-w-3xl">
      {#each sections as section (section.key)}
        <TableSection>
          {#snippet heading()}
            <span class={section.key === 'needs-you' ? 'text-brand-strong' : 'text-muted-foreground'}>{section.label}</span>
          {/snippet}
          {#each section.orders as order (order.id)}
            <TableRow class={cn(order.section === 'ended' && 'text-muted-foreground')}>
              <TableCell class="wrap-break-word">
                <a id="order-link-{order.id}" {...navigate(order.href)} class={cn('underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink', order.section !== 'ended' && 'font-semibold')}>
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
                {#if order.created}<Timestamp id="order-submitted-{order.id}" {...order.created} />{/if}
              </TableCell>
              <TableCell class="whitespace-nowrap">
                {#if order.ended}<Timestamp id="order-ended-{order.id}" {...order.ended} />{/if}
              </TableCell>
              <TableCell align="right" class="whitespace-nowrap">{order.spent} / {order.budget}</TableCell>
            </TableRow>
          {/each}
        </TableSection>
      {/each}
    </Table>
  {/if}

  {#if more}
    <Button variant="outline" size="sm" class="self-start" onclick={onLoadMore}>Load more Work Orders</Button>
  {/if}
</Page>
