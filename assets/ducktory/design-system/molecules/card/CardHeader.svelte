<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<div data-slot="card-header" class={cn('flex flex-col gap-1.5', className)} {...rest}>
  {@render children?.()}
</div>
