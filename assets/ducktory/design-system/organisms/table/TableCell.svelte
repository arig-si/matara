<script lang="ts">
  import type { HTMLTdAttributes } from 'svelte/elements'
  import { toneText, type Tone } from '../../tones'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLTdAttributes, 'align'> {
    align?: 'left' | 'right'
    tone?: Tone
    breakWords?: boolean
    singleLine?: boolean
  }

  let { align = 'left', tone, breakWords = false, singleLine = false, class: className, children, ...rest }: Props = $props()
</script>

<td data-tone={tone} class={cn('px-4 py-3 align-top', align === 'right' && 'text-right tabular-nums', tone && toneText[tone], breakWords && 'wrap-break-word', singleLine && 'whitespace-nowrap', className)} {...rest}>
  {@render children?.()}
</td>
