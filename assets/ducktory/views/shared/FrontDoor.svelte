<script lang="ts">
  import type { Snippet } from 'svelte'
  import { BrandPanel, SplitPage } from '../../design-system'

  let { children }: { children: Snippet } = $props()
</script>

<SplitPage>
  {#snippet aside()}<BrandPanel tagline="Coordinate work across agents." />{/snippet}
  {@render children()}
</SplitPage>
