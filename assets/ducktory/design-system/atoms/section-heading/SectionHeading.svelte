<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLHeadingElement> = $props()
</script>

<h2 data-slot="section-heading" class={cn('font-display text-heading leading-tight font-bold', className)} {...rest}>
  {@render children?.()}
</h2>
