<script lang="ts">
  import { Button, buttonVariants } from '../design-system'
  import Floors, { type Floor } from '../views/floors/Floors.svelte'
  import Orders, { type Order } from '../views/orders/Orders.svelte'
  import { patch } from '../views/shared/links'

  interface Props {
    page: 'orders' | 'floors'
    empty: boolean
    opened: string | null
    orders: Order[]
    floors: Floor[]
    more: boolean
    onLoadMore: () => void
    onReorder: () => void
    onFlash: (kind: 'info' | 'error') => void
  }

  let { page, empty, opened, orders, floors, more, onLoadMore, onReorder, onFlash }: Props = $props()

  const url = (nextPage: string, nextEmpty: boolean) =>
    `/dev/playground?tab=views&page=${nextPage}${nextEmpty ? '&state=empty' : ''}`
  const choice = (current: boolean) => buttonVariants({ variant: current ? 'primary' : 'outline', size: 'sm' })
</script>

<div class="flex flex-col gap-4">
  <div class="flex flex-wrap items-center gap-x-6 gap-y-3 rounded-xl bg-paper p-4">
    <nav aria-label="View" class="flex gap-2">
      <a {...patch(url('orders', empty))} aria-current={page === 'orders' ? 'page' : undefined} class={choice(page === 'orders')}>Work Orders</a>
      <a {...patch(url('floors', empty))} aria-current={page === 'floors' ? 'page' : undefined} class={choice(page === 'floors')}>Floors</a>
    </nav>
    <nav aria-label="State" class="flex gap-2">
      <a {...patch(url(page, false))} aria-current={empty ? undefined : 'true'} class={choice(!empty)}>With rows</a>
      <a {...patch(url(page, true))} aria-current={empty ? 'true' : undefined} class={choice(empty)}>Empty</a>
    </nav>
    <div class="flex flex-wrap gap-2">
      <Button size="sm" variant="ghost" onclick={onReorder}>Reorder rows</Button>
      <Button size="sm" variant="ghost" onclick={() => onFlash('info')}>Flash info</Button>
      <Button size="sm" variant="ghost" onclick={() => onFlash('error')}>Flash error</Button>
    </div>
    {#if opened}<p class="text-sm font-semibold">Opened {opened}</p>{/if}
  </div>

  <div class="rounded-xl border-2 border-dashed border-sand-300">
    {#if page === 'orders'}
      <Orders {orders} {more} {onLoadMore} />
    {:else}
      <Floors {floors} {more} {onLoadMore} />
    {/if}
  </div>
</div>
