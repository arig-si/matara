<script lang="ts">
  import type { HTMLAnchorAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import { linkClasses } from './classes'

  let { class: className, children, ...rest }: HTMLAnchorAttributes = $props()
</script>

<a data-slot="link" class={cn(linkClasses, 'in-data-[tone=secondary]:font-normal', className)} {...rest}>
  {@render children?.()}
</a>
