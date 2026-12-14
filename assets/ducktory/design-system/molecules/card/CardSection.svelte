<script lang="ts">
  import type { Snippet } from 'svelte'
  import BlockStack from '../../atoms/block-stack/BlockStack.svelte'
  import SectionHeading from '../../atoms/section-heading/SectionHeading.svelte'
  import Separator from '../../atoms/separator/Separator.svelte'
  import CardTitle from './CardTitle.svelte'

  interface Props {
    title: string
    text?: string
    variant?: 'section' | 'minor'
    children?: Snippet
  }

  let { title, text, variant = 'section', children }: Props = $props()

  const titleId = $props.id()
</script>

<BlockStack element="section" gap={variant === 'minor' ? 'small' : 'medium'} data-name="card-section" aria-labelledby={titleId}>
  {#if variant === 'minor'}
    <SectionHeading variant="minor" id={titleId}>{title}</SectionHeading>
  {:else}
    <Separator />
    <CardTitle id={titleId}>{title}</CardTitle>
  {/if}
  {#if text}<p class="whitespace-pre-wrap">{text}</p>{/if}
  {@render children?.()}
</BlockStack>
