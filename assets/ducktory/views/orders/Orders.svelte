<script lang="ts" module>
  import type { Moment } from '../../design-system'
  import type { OrderState } from '../shared/StateBadge.svelte'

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
    Link,
    Page,
    PageHeader,
    Table,
    TableCell,
    TableRow,
    TableSection,
    Timestamp,
    SecondaryText,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import { navigate } from '../shared/links'
  import PromptForUserAgent from '../shared/PromptForUserAgent.svelte'
  import StateBadge, { orderStates } from '../shared/StateBadge.svelte'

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
    { label: 'Submitted', holds: 'value' as const },
    { label: 'Ended', holds: 'value' as const },
    { label: 'Spend / Budget', align: 'right' as const, holds: 'value' as const },
  ]

  const waiting = (count: number, one: string, many: string) => `Needs you · ${count} ${count === 1 ? one : many}`
</script>

{#snippet loadMore()}
  <Button variant="outline" size="sm" onclick={onLoadMore}>Load more Work Orders</Button>
{/snippet}

<Page width="wide" actions={more ? loadMore : undefined}>
  {#snippet header()}
    <PageHeader title="Work Orders" />
  {/snippet}

  {#if orders.length === 0}
    <EmptyState title="No Work Orders yet">
      <PromptForUserAgent opening="Submit your first Work Order" prompt={firstWorkOrderPrompt} />
    </EmptyState>
  {:else}
    <Table label="Work Orders" {columns}>
      {#each sections as section (section.key)}
        <TableSection tone={section.key === 'needs-you' ? 'attention' : 'secondary'}>
          {#snippet heading()}{section.label}{/snippet}
          {#each section.orders as order (order.id)}
            <TableRow tone={order.section === 'ended' ? 'secondary' : undefined}>
              <TableCell>
                <Link id="order-link-{order.id}" {...navigate(order.href)}>
                  {order.title}
                </Link>
              </TableCell>
              <TableCell tone="secondary">{order.floorName}</TableCell>
              <TableCell>
                {#if order.section === 'ended'}
                  {orderStates[order.state].label}
                {:else}
                  <StateBadge state={order.state} />
                {/if}
                {#if order.section === 'needs-you' && order.askCount > 0}
                  <SecondaryText class="mt-tight block whitespace-nowrap">{waiting(order.askCount, 'open Ask', 'open Asks')}</SecondaryText>
                {/if}
                {#if order.section === 'needs-you' && order.approvalCount > 0}
                  <SecondaryText class="mt-tight block whitespace-nowrap">{waiting(order.approvalCount, 'approval waiting', 'approvals waiting')}</SecondaryText>
                {/if}
              </TableCell>
              <TableCell>
                {#if order.created}<Timestamp id="order-submitted-{order.id}" {...order.created} />{/if}
              </TableCell>
              <TableCell>
                {#if order.ended}<Timestamp id="order-ended-{order.id}" {...order.ended} />{/if}
              </TableCell>
              <TableCell>{order.spent} / {order.budget}</TableCell>
            </TableRow>
          {/each}
        </TableSection>
      {/each}
    </Table>
  {/if}

</Page>
