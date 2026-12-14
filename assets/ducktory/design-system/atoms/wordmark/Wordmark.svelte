<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    /** inverted: paper letters, for dark grounds. */
    tone?: 'default' | 'inverted'
  }

  let { tone = 'default', class: className, ...rest }: Props = $props()
</script>

<!--
  Set in Outfit Black until a custom-drawn wordmark exists. The K's leg is an
  orange copy of the K clipped on the brand cut (54°, the beak's angle), so it
  marks where "duck" ends. The clip is tuned to Outfit's K: retune it if the
  font changes.
-->
<span
  role="img"
  aria-label="Ducktory"
  class={cn(
    'inline-block font-display text-[3rem] leading-none font-black tracking-[-0.02em] select-none',
    tone === 'default' ? 'text-ink' : 'text-paper',
    className,
  )}
  {...rest}
><span aria-hidden="true">DUC<span class="k">K<span class="leg">K</span></span>TORY</span></span>

<style>
  .k {
    position: relative;
    display: inline-block;
  }

  .leg {
    position: absolute;
    inset: 0;
    color: var(--dt-orange);
    clip-path: polygon(20.4% 100%, 68.4% 51.3%, 108.5% 51.3%, 108.5% 100%);
  }
</style>
