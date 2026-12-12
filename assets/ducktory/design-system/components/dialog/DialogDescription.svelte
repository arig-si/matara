<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { DialogDescription as Base } from '@ui-sdk/svelte/dialog'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-[0.9375rem] text-muted-foreground', className as string)} {...rest} />
