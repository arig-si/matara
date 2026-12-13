<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { FieldError as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('text-[0.8125rem] font-medium text-destructive', className as string)} {...rest} />
