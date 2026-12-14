<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuGroupLabel as Base } from '@ui-sdk/svelte/menu'
  import { cn } from '../../utils'

  type Props = ComponentProps<typeof Base> & {
    variant?: 'heading' | 'email'
  }

  let { variant = 'heading', class: className, ...rest }: Props = $props()

  const variants = {
    heading: 'tracking-wide uppercase',
    email: 'max-w-[17.25rem] wrap-anywhere',
  }
</script>

<Base class={cn('px-2.5 pt-2 pb-1 text-xs font-semibold text-muted-foreground', variants[variant], className as string)} {...rest} />
