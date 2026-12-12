<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Button as Base } from '@ui-sdk/svelte/button'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from './variants'

  type Props = ComponentProps<typeof Base> & {
    variant?: ButtonVariant
    size?: ButtonSize
  }

  let { variant = 'primary', size = 'md', class: className, ...rest }: Props = $props()
</script>

<Base class={buttonVariants({ variant, size, class: className as string })} {...rest} />
