<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuContent as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  let { class: className, sideOffset = 6, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base
  {sideOffset}
  class={cn(
    'z-50 min-w-48 rounded-lg border-2 border-ink bg-popover p-1 text-popover-foreground shadow-lg outline-none',
    'origin-(--transform-origin) transition-[opacity,scale] duration-150 data-starting-style:scale-95 data-starting-style:opacity-0 data-ending-style:scale-95 data-ending-style:opacity-0 motion-reduce:transition-none',
    className as string,
  )}
  {...rest}
/>
