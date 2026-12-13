<script lang="ts">
  import { getContext, type Snippet } from 'svelte'
  import { cn } from '../../utils'

  interface Props {
    heading: Snippet
    tone?: 'attention' | 'secondary'
    children?: Snippet
  }

  let { heading, tone, children }: Props = $props()

  const width = getContext<() => number>('table-width')
</script>

<tbody>
  <tr class="border-t-2 border-sand-200 bg-muted">
    <th scope="rowgroup" colspan={width()} class={cn('px-4 py-2 text-sm font-bold', tone === 'attention' && 'text-brand-strong', tone === 'secondary' && 'text-muted-foreground')}>
      {@render heading()}
    </th>
  </tr>
  {@render children?.()}
</tbody>
