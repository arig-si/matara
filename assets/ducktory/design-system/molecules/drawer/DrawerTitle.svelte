<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { DrawerTitle as Base } from '@ui-sdk/svelte/drawer'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('pr-10 font-display text-xl leading-tight font-bold wrap-anywhere', className as string)} {...rest} />
