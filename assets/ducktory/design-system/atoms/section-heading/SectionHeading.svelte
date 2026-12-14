<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLHeadingElement> = $props()
</script>

<h2 class={cn('font-display text-heading leading-tight font-bold', className)} {...rest} data-slot="section-heading">
  {@render children?.()}
</h2>
