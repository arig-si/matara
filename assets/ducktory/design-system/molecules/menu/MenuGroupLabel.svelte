<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuGroupLabel as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('px-2.5 pt-2 pb-1 text-xs font-semibold tracking-wide text-muted-foreground uppercase', className as string)} {...rest} />
