<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuGroupLabel as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  type Props = ComponentProps<typeof Base> & { verbatim?: boolean }

  let { verbatim = false, class: className, ...rest }: Props = $props()
</script>

<Base class={cn('px-2.5 pt-2 pb-1 text-xs font-semibold tracking-wide text-muted-foreground uppercase', verbatim && 'tracking-normal normal-case wrap-anywhere', className as string)} {...rest} />
