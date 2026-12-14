<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { gapClasses, type Gap } from '../../spacing'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLDivElement> {
    gap?: Gap
    align?: 'stretch' | 'start' | 'center'
  }

  let { gap = 'medium', align = 'stretch', class: className, children, ...rest }: Props = $props()

  const alignments = { stretch: 'items-stretch', start: 'items-start', center: 'items-center' }
</script>

<div data-slot="block-stack" class={cn('flex min-w-0 flex-col', gapClasses[gap], alignments[align], className)} {...rest}>
  {@render children?.()}
</div>
