<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { FieldLabel as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-sm font-semibold text-foreground data-disabled:opacity-50', className as string)} {...rest} />
