<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { alignClasses, gapClasses, justifyClasses, type Align, type Gap, type Justify, type StackElement } from '../../spacing'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLElement> {
    gap?: Gap
    align?: Align
    justify?: Justify
    element?: StackElement
  }

  let { gap = 'medium', align = 'center', justify = 'start', element = 'div', class: className, children, ...rest }: Props = $props()
</script>

<svelte:element this={element} class={cn('flex min-w-0 flex-wrap', gapClasses[gap], alignClasses[align], justifyClasses[justify], className)} {...rest} data-slot="inline-stack">
  {@render children?.()}
</svelte:element>
