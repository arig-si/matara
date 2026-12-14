<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuTrigger as Base } from '@ui-sdk/svelte/menu'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from '../../atoms/button/variants'
  import { cn } from '../../utils'

  type Props = ComponentProps<typeof Base> & {
    variant?: ButtonVariant
    size?: ButtonSize
    round?: boolean
  }

  let { variant, size, round = false, class: className, ...rest }: Props = $props()

  const classes = $derived(
    variant
      ? buttonVariants({ variant, size, class: cn(round && 'rounded-full', className as string) })
      : (className as string),
  )
</script>

<Base class={classes} {...rest} />
