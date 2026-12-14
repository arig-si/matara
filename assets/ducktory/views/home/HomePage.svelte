<script lang="ts">
  import Home from './Home.svelte'

  interface Props {
    floorsHref: string
    ordersHref: string
  }

  let { floorsHref, ordersHref }: Props = $props()
</script>

<Home {floorsHref} {ordersHref} />
