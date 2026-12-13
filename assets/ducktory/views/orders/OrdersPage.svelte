<script lang="ts">
  import type { Live } from 'live_svelte'
  import Orders, { type Order } from './Orders.svelte'

  let { orders, more, live }: { orders: Order[]; more: boolean; live?: Live } = $props()
</script>

<Orders {orders} {more} onLoadMore={() => live?.pushEvent('more', {})} />
