<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { FieldLegend as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('mb-1 font-display text-base font-bold', className as string)} {...rest} />
