<script lang="ts">
  import type { HTMLTdAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLTdAttributes, 'align'> {
    align?: 'left' | 'right'
    secondary?: boolean
  }

  let { align = 'left', secondary = false, class: className, children, ...rest }: Props = $props()
</script>

<td class={cn('px-4 py-3 align-top', align === 'right' && 'text-right tabular-nums', secondary && 'text-muted-foreground', className)} {...rest}>
  {@render children?.()}
</td>
