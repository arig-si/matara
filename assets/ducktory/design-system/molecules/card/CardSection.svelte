<script lang="ts">
  import type { Snippet } from 'svelte'
  import BlockStack from '../../atoms/block-stack/BlockStack.svelte'
  import Separator from '../../atoms/separator/Separator.svelte'
  import CardTitle from './CardTitle.svelte'

  let { title, text, children }: { title: string; text?: string; children?: Snippet } = $props()

  const titleId = $props.id()
</script>

<BlockStack element="section" data-name="card-section" aria-labelledby={titleId}>
  <Separator />
  <CardTitle id={titleId}>{title}</CardTitle>
  {#if text}<p class="whitespace-pre-line">{text}</p>{/if}
  {@render children?.()}
</BlockStack>
