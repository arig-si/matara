<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import { surfaceClasses, type SurfaceRole } from './roles'

  interface Props extends HTMLAttributes<HTMLElement> {
    role?: never
    surface?: SurfaceRole
    element?: 'div' | 'section' | 'pre'
  }

  let { surface = 'card', element = 'div', class: className, children, ...rest }: Props = $props()
</script>

<svelte:element this={element} class={cn(surfaceClasses[surface], className)} {...rest} data-surface={surface}>
  {@render children?.()}
</svelte:element>
