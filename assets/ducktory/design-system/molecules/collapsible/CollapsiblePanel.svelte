<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { CollapsiblePanel as Base } from '@ui-sdk/svelte/collapsible'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('flex w-full min-w-0 flex-col gap-3', className as string)} {...rest} />
