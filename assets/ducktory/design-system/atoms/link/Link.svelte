<script lang="ts">
  import type { HTMLAnchorAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLAnchorAttributes {
    secondary?: boolean
  }

  let { secondary = false, class: className, children, ...rest }: Props = $props()
</script>

<a data-slot="link" class={cn('font-semibold underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink', secondary && 'font-normal', className)} {...rest}>
  {@render children?.()}
</a>
