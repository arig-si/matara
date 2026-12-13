<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLSpanElement> = $props()
</script>

<span data-slot="attention-text" class={cn('text-sm font-semibold text-brand-strong', className)} {...rest}>
  {@render children?.()}
</span>
