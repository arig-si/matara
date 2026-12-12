<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuSeparator as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('-mx-1 my-1 h-0.5 bg-border', className as string)} {...rest} />
