<script lang="ts">
  import type { HTMLAnchorAttributes } from 'svelte/elements'
  import { buttonVariants, type ButtonSize, type ButtonVariant } from '../button/variants'

  interface Props extends HTMLAnchorAttributes {
    variant?: ButtonVariant
    size?: ButtonSize
  }

  let { variant = 'primary', size = 'md', class: className, children, ...rest }: Props = $props()
</script>

<a class={buttonVariants({ variant, size, class: className as string })} {...rest}>
  {@render children?.()}
</a>
