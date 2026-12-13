<script lang="ts">
  import type { HTMLTdAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLTdAttributes, 'align'> {
    align?: 'left' | 'right'
  }

  let { align = 'left', class: className, children, ...rest }: Props = $props()
</script>

<td class={cn('px-4 py-3 align-top', align === 'right' && 'text-right tabular-nums', className)} {...rest}>
  {@render children?.()}
</td>
