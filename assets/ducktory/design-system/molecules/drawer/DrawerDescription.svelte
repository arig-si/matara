<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { DrawerDescription as Base } from '@ui-sdk/svelte/drawer'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-body text-muted-foreground', className as string)} {...rest} />
