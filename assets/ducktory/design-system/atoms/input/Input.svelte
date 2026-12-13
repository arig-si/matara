<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Input as Base } from '@ui-sdk/svelte/input'
  import { cn } from '../../utils'

  let { value = $bindable(), class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:value class={cn('h-10 w-full min-w-0 rounded-md border-2 border-input bg-popover px-3 text-[0.9375rem] text-foreground placeholder:text-sand-550 transition-[border-color,box-shadow] outline-none hover:border-sand-700 focus-visible:border-ink focus-visible:ring-4 focus-visible:ring-duck-200 disabled:cursor-not-allowed disabled:opacity-50 aria-invalid:border-destructive data-invalid:border-destructive aria-invalid:focus-visible:ring-destructive-soft', className as string)} {...rest} />
