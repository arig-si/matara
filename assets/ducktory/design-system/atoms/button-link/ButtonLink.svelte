<script lang="ts">
  import type { HTMLAnchorAttributes } from 'svelte/elements'
  import { Button as Base } from '@ui-sdk/svelte/button'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from '../button/variants'

  interface Props extends HTMLAnchorAttributes {
    variant?: ButtonVariant
    size?: ButtonSize
    disabled?: boolean
  }

  let { variant = 'primary', size = 'md', class: className, children, ...rest }: Props = $props()
</script>

<Base class={buttonVariants({ variant, size, class: className as string })} {...rest}>
  {#snippet render({ props })}
    <a {...props}>{@render children?.()}</a>
  {/snippet}
</Base>
