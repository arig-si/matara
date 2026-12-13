<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLElement> = $props()
</script>

<p data-slot="card-description" class={cn('text-caption text-muted-foreground', className)} {...rest}>
  {@render children?.()}
</p>
