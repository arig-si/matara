<script lang="ts">
  import type { Snippet } from 'svelte'
  import BlockStack from '../../atoms/block-stack/BlockStack.svelte'
  import Separator from '../../atoms/separator/Separator.svelte'
  import CardTitle from './CardTitle.svelte'

  let { title, children }: { title: string; children?: Snippet } = $props()

  const titleId = $props.id()
</script>

<BlockStack element="section" data-slot="card-section" aria-labelledby={titleId}>
  <Separator />
  <CardTitle id={titleId}>{title}</CardTitle>
  {@render children?.()}
</BlockStack>
