<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLTableRowElement> {
    secondary?: boolean
  }

  let { secondary = false, class: className, children, ...rest }: Props = $props()
</script>

<tr class={cn('border-t border-sand-200 first:border-t-0', secondary && 'text-muted-foreground', className)} {...rest}>
  {@render children?.()}
</tr>
