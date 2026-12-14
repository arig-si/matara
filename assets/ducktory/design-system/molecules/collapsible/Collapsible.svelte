<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Collapsible as Base } from '@ui-sdk/svelte/collapsible'
  import { cn } from '../../utils'

  let { open = $bindable(), class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:open class={cn('flex w-full min-w-0 flex-col items-start gap-3', className as string)} {...rest} />
