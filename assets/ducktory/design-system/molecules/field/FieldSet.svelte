<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { FieldSet as Base } from '@ui-sdk/svelte/field'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('flex flex-col gap-4 border-0 p-0', className as string)} {...rest} />
