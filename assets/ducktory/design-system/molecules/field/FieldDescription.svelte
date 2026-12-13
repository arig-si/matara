<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { FieldDescription as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-[0.8125rem] text-muted-foreground', className as string)} {...rest} />
