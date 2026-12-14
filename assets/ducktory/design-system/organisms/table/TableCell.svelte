<script lang="ts">
  import { getContext } from 'svelte'
  import type { HTMLTdAttributes } from 'svelte/elements'
  import { toneText, type Tone } from '../../tones'
  import { cn } from '../../utils'
  import type { TableColumn } from './Table.svelte'

  interface Props extends Omit<HTMLTdAttributes, 'align'> {
    tone?: Tone
  }

  let { tone, class: className, children, ...rest }: Props = $props()

  const columns = getContext<() => TableColumn[]>('table-columns')
  const index = getContext<() => number>('table-next-column')()
  const column = $derived(columns()[index])
</script>

<td
  data-tone={tone}
  class={cn(
    'px-4 py-3 align-top wrap-break-word',
    column?.align === 'right' && 'text-right tabular-nums',
    column?.holds === 'value' && 'whitespace-nowrap',
    tone && toneText[tone],
    className,
  )}
  {...rest}
>
  {@render children?.()}
</td>
