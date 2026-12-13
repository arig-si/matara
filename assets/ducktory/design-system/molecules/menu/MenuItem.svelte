<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuItem as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('flex cursor-pointer items-center gap-2.5 rounded-md px-2.5 py-2 text-[0.9375rem] outline-none select-none data-highlighted:bg-brand-soft data-disabled:cursor-not-allowed data-disabled:opacity-40 [&_svg]:size-4 [&_svg]:opacity-80', className as string)} {...rest} />
