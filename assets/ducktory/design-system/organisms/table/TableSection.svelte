<script lang="ts">
  import { getContext, type Snippet } from 'svelte'
  import { toneText, type Tone } from '../../tones'
  import { cn } from '../../utils'

  interface Props {
    heading: Snippet
    tone?: Tone
    children?: Snippet
  }

  let { heading, tone, children }: Props = $props()

  const columns = getContext<() => unknown[]>('table-columns')
</script>

<tbody>
  <tr class="border-t-2 border-sand-200 bg-muted">
    <th scope="rowgroup" colspan={columns().length} class={cn('px-4 py-2 text-sm font-bold', tone && toneText[tone])}>
      {@render heading()}
    </th>
  </tr>
  {@render children?.()}
</tbody>
