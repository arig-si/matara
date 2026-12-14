<script lang="ts">
  import type { Snippet } from 'svelte'
  import InlineStack from '../../atoms/inline-stack/InlineStack.svelte'

  interface Props {
    title: string
    titleId?: string
    marks?: Snippet
    actions?: Snippet
  }

  let { title, titleId, marks, actions }: Props = $props()
</script>

<InlineStack element="header" justify="between" data-name="section-heading">
  <InlineStack gap="small">
    <h2 id={titleId} class="font-display text-heading leading-tight font-bold">{title}</h2>
    {@render marks?.()}
  </InlineStack>
  {#if actions}<InlineStack gap="small">{@render actions()}</InlineStack>{/if}
</InlineStack>
