<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { HTMLAttributes } from 'svelte/elements'
  import InlineStack from '../../atoms/inline-stack/InlineStack.svelte'
  import { cn } from '../../utils'
  import CardTitle from './CardTitle.svelte'

  interface Props extends Omit<HTMLAttributes<HTMLElement>, 'title'> {
    title?: string
    titleId?: string
    marks?: Snippet
    actions?: Snippet
  }

  let { title, titleId, marks, actions, class: className, children, ...rest }: Props = $props()
</script>

<div data-slot="card-header" class={cn('flex flex-col gap-1.5', className)} {...rest}>
  {#if title}
    <InlineStack justify="between">
      <InlineStack gap="small">
        <CardTitle id={titleId}>{title}</CardTitle>
        {@render marks?.()}
      </InlineStack>
      {#if actions}<InlineStack gap="small">{@render actions()}</InlineStack>{/if}
    </InlineStack>
  {/if}
  {@render children?.()}
</div>
