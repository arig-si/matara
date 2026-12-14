<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Input as Base } from '@ui-sdk/svelte/input'
  import { cn } from '../../utils'
  import { inputClasses } from './classes'

  let { value = $bindable(), class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:value class={cn(inputClasses, className as string)} {...rest} />
