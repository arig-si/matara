<script lang="ts">
  import Home from './Home.svelte'

  let { signedIn }: { signedIn: boolean } = $props()
</script>

<Home {signedIn} />
