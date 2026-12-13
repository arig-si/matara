<script lang="ts">
  import type { HTMLTdAttributes } from 'svelte/elements'
  import { toneText, type Tone } from '../../tones'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLTdAttributes, 'align'> {
    align?: 'left' | 'right'
    tone?: Tone
  }

  let { align = 'left', tone, class: className, children, ...rest }: Props = $props()
</script>

<td data-tone={tone} class={cn('px-4 py-3 align-top', align === 'right' && 'text-right tabular-nums', tone && toneText[tone], className)} {...rest}>
  {@render children?.()}
</td>
