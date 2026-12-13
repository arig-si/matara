<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import DuckIcon, { type DuckMood } from '../../atoms/duck-icon/DuckIcon.svelte'
  import Wordmark from '../../atoms/wordmark/Wordmark.svelte'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    /** horizontal: duck left of the wordmark. stacked: duck above it. */
    layout?: 'horizontal' | 'stacked'
    mood?: DuckMood
  }

  let { layout = 'horizontal', mood = 'default', class: className, ...rest }: Props = $props()
</script>

<span
  role="img"
  aria-label="Ducktory"
  class={cn(
    'inline-flex text-[3rem]',
    layout === 'horizontal' ? 'flex-row items-center gap-[0.12em]' : 'flex-col items-center gap-[0.15em]',
    className,
  )}
  {...rest}
>
  <DuckIcon {mood} class={layout === 'horizontal' ? 'h-[1.45em] w-auto' : 'h-[1.6em] w-auto'} />
  <Wordmark aria-hidden="true" role="presentation" aria-label={undefined} class="text-[1em]" />
</span>
