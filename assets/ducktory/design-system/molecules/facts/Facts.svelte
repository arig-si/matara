<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLDListElement> = $props()
</script>

<dl data-slot="facts" class={cn('flex flex-wrap gap-x-8 gap-y-4', className)} {...rest}>
  {@render children?.()}
</dl>
