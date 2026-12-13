<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { TabsPanel as Base } from '@ui-sdk/svelte/tabs'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-base outline-none focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-ring rounded-md', className as string)} {...rest} />
