<script lang="ts">
  import type { Snippet } from 'svelte'

  interface Props {
    aside: Snippet
    children?: Snippet
  }

  let { aside, children }: Props = $props()
</script>

<div class="mx-auto grid w-full max-w-5xl gap-loose px-4 py-8 sm:px-8 lg:grid-cols-2 lg:py-12">
  <div class="min-w-0">{@render aside()}</div>
  <div class="flex min-w-0 flex-col justify-center">{@render children?.()}</div>
</div>
