<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLTableSectionElement> = $props()
</script>

<thead class={cn('bg-card', className)} {...rest}>
  {@render children?.()}
</thead>
