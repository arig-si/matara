<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLHeadingElement> {
    level?: 2 | 3
  }

  let { level = 3, class: className, children, ...rest }: Props = $props()
</script>

<svelte:element this={`h${level}`} data-slot="card-title" class={cn('font-display leading-tight font-bold', level === 2 ? 'text-heading' : 'text-title', className)} {...rest}>
  {@render children?.()}
</svelte:element>
