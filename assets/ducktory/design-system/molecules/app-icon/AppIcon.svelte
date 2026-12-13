<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import DuckIcon, { type DuckMood } from '../../atoms/duck-icon/DuckIcon.svelte'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    mood?: DuckMood
    /** light: paper tile, ink lines. dark: ink tile, inverted paper lines. */
    tone?: 'light' | 'dark'
  }

  let { mood = 'default', tone = 'light', class: className, ...rest }: Props = $props()
</script>

<!-- Placement follows the master icon: duck at 69% of the tile, a touch right and up. -->
<span
  role="img"
  aria-label="Ducktory"
  class={cn(
    'inline-grid size-32 place-items-center rounded-[22.5%]',
    tone === 'light' ? 'bg-paper ring-1 ring-sand-300' : 'bg-ink',
    className,
  )}
  {...rest}
>
  <DuckIcon
    {mood}
    variant={tone === 'light' ? 'outline' : 'inverted'}
    class="w-[69%] translate-x-[2%] -translate-y-[1.5%]"
  />
</span>
