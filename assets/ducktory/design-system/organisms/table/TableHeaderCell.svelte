<script lang="ts">
  import type { HTMLThAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLThAttributes, 'align'> {
    align?: 'left' | 'right'
  }

  let { align = 'left', class: className, children, ...rest }: Props = $props()
</script>

<th scope="col" class={cn('border-b-2 border-sand-200 px-4 py-2.5 text-xs font-semibold tracking-wide text-muted-foreground uppercase', align === 'right' && 'text-right', className)} {...rest}>
  {@render children?.()}
</th>
