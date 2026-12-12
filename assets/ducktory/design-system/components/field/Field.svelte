<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Field as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('flex flex-col gap-1.5', className as string)} {...rest} />
