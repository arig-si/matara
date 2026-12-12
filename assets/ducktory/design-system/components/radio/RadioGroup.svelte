<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { RadioGroup as Base } from '@ui-sdk/svelte/radio'
  import { cn } from '../../utils'

  let { value = $bindable(), class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:value class={cn('flex flex-col gap-2.5', className as string)} {...rest} />
