<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLTableRowElement> = $props()
</script>

<tr class={cn('border-t border-sand-200 first:border-t-0', className)} {...rest}>
  {@render children?.()}
</tr>
