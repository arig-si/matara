<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<div data-slot="card-footer" class={cn('flex items-center gap-2', className)} {...rest}>
  {@render children?.()}
</div>
