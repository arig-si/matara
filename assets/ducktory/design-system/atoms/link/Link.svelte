<script lang="ts">
  import type { HTMLAnchorAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAnchorAttributes = $props()
</script>

<a data-slot="link" class={cn('font-semibold underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink in-data-[tone=secondary]:font-normal', className)} {...rest}>
  {@render children?.()}
</a>
