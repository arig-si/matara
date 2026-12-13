<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<div data-slot="card-content" class={cn('flex flex-col gap-4', className)} {...rest}>
  {@render children?.()}
</div>
