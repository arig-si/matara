<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import { DUCK_LOADER_FRAMES, duckLoaderSprite } from './duck-loader-sprite'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    /** Rendered size in px. Multiples of 64 keep the pixels crisp. */
    size?: number
    /** Announced to screen readers. */
    label?: string
  }

  let { size = 64, label = 'Loading', class: className, style, ...rest }: Props = $props()
</script>

<span
  role="status"
  aria-label={label}
  class={cn('duck-loader inline-block shrink-0', className)}
  style="--size: {size}px; --frames: {DUCK_LOADER_FRAMES}; --sprite: url({duckLoaderSprite}); {style ?? ''}"
  {...rest}
></span>

<style>
  .duck-loader {
    width: var(--size);
    height: var(--size);
    background-image: var(--sprite);
    background-repeat: no-repeat;
    background-size: calc(var(--frames) * 100%) 100%;
    image-rendering: pixelated;
    animation: duck-loader 2.4s steps(24, jump-none) infinite;
  }

  @keyframes duck-loader {
    from {
      background-position: 0% 0;
    }
    to {
      background-position: 100% 0;
    }
  }

  @media (prefers-reduced-motion: reduce) {
    .duck-loader {
      animation: none;
    }
  }
</style>
