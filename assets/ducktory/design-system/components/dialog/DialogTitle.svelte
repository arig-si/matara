<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { DialogTitle as Base } from '@ui-sdk/svelte/dialog'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('font-display text-xl leading-tight font-bold', className as string)} {...rest} />
