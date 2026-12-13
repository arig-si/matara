<script lang="ts">
  import type { Live } from 'live_svelte'
  import Floors, { type Floor } from './Floors.svelte'

  let { floors, more, live }: { floors: Floor[]; more: boolean; live?: Live } = $props()
</script>

<Floors {floors} {more} onLoadMore={() => live?.pushEvent('more', {})} />
