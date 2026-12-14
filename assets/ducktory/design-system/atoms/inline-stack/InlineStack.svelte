<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { gapClasses, type Gap } from '../../spacing'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLDivElement> {
    gap?: Gap
    align?: 'start' | 'center' | 'baseline'
    justify?: 'start' | 'between' | 'end'
  }

  let { gap = 'small', align = 'center', justify = 'start', class: className, children, ...rest }: Props = $props()

  const alignments = { start: 'items-start', center: 'items-center', baseline: 'items-baseline' }
  const justifications = { start: 'justify-start', between: 'justify-between', end: 'justify-end' }
</script>

<div data-slot="inline-stack" class={cn('flex min-w-0 flex-wrap', gapClasses[gap], alignments[align], justifications[justify], className)} {...rest}>
  {@render children?.()}
</div>
