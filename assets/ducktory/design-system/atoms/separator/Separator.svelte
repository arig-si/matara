<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Separator as Base } from '@ui-sdk/svelte/separator'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('shrink-0 bg-border data-[orientation=horizontal]:h-0.5 data-[orientation=horizontal]:w-full data-[orientation=vertical]:w-0.5 data-[orientation=vertical]:self-stretch rounded-full', className as string)} {...rest} />
