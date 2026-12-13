<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLTableSectionElement> = $props()
</script>

<tbody class={cn('', className)} {...rest}>
  {@render children?.()}
</tbody>
