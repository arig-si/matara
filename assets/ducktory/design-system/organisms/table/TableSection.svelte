<script lang="ts">
  import { getContext, type Snippet } from 'svelte'

  let { heading, children }: { heading: Snippet; children?: Snippet } = $props()

  const width = getContext<() => number>('table-width')
</script>

<tbody>
  <tr class="border-t-2 border-sand-200 bg-muted">
    <th scope="rowgroup" colspan={width()} class="px-4 py-2 text-sm font-bold">
      {@render heading()}
    </th>
  </tr>
  {@render children?.()}
</tbody>
