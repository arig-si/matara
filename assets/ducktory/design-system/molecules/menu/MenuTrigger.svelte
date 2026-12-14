<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuTrigger as Base } from '@ui-sdk/svelte/menu'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from '../../atoms/button/variants'
  import { cn } from '../../utils'

  type Props = ComponentProps<typeof Base> & {
    variant?: ButtonVariant | 'avatar'
    size?: ButtonSize
  }

  let { variant, size, class: className, ...rest }: Props = $props()

  const classes = $derived.by(() => {
    if (variant === 'avatar') {
      return buttonVariants({ variant: 'outline', size: 'icon-sm', class: cn('rounded-full', className as string) })
    }
    return variant ? buttonVariants({ variant, size, class: className as string }) : (className as string)
  })
</script>

<Base class={classes} {...rest} />
