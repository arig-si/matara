<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Tabs as Base } from '@ui-sdk/svelte/tabs'
  import { cn } from '../../utils'

  let { value = $bindable(), class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:value class={cn('flex flex-col gap-4', className as string)} {...rest} />
