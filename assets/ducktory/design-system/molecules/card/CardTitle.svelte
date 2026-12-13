<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<h3 data-slot="card-title" class={cn('font-display text-title leading-tight font-bold', className)} {...rest}>
  {@render children?.()}
</h3>
