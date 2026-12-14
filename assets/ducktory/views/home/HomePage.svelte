<script lang="ts">
  import Home from './Home.svelte'

  interface Props {
    signedIn: boolean
    floorsHref: string
    ordersHref: string
    logInHref: string
  }

  let { signedIn, floorsHref, ordersHref, logInHref }: Props = $props()
</script>

<Home {signedIn} {floorsHref} {ordersHref} {logInHref} />
