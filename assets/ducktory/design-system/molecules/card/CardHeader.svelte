<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { HTMLAttributes } from 'svelte/elements'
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
    <div class="flex flex-wrap items-center justify-between gap-medium">
      <div class="flex flex-wrap items-center gap-small">
        <CardTitle id={titleId}>{title}</CardTitle>
        {@render marks?.()}
      </div>
      {#if actions}<div class="flex flex-wrap items-center gap-small">{@render actions()}</div>{/if}
    </div>
  {/if}
  {@render children?.()}
</div>
