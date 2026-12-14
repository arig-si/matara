<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText } from '../../tones'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLHeadingElement> {
    variant?: 'section' | 'minor'
  }

  let { variant = 'section', class: className, children, ...rest }: Props = $props()

  const variants = {
    section: 'font-display text-heading leading-tight font-bold',
    minor: cn('text-caption font-semibold', toneText.secondary),
  }
</script>

{#snippet content()}
  {@render children?.()}
{/snippet}

{#if variant === 'minor'}
  <h3 class={cn(variants.minor, className)} {...rest} data-slot="section-heading">{@render content()}</h3>
{:else}
  <h2 class={cn(variants.section, className)} {...rest} data-slot="section-heading">{@render content()}</h2>
{/if}
