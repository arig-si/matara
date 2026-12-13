<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<div data-slot="card" class={cn('flex flex-col gap-5 rounded-xl border-2 border-sand-200 bg-card p-6 text-card-foreground', className)} {...rest}>
  {@render children?.()}
</div>
