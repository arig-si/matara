<script lang="ts">
  import type { Snippet } from 'svelte'

  let { columns, children }: { columns: number; children?: Snippet } = $props()
</script>

<tr class="border-t-2 border-sand-200 bg-muted">
  <th scope="colgroup" colspan={columns} class="px-4 py-2 text-sm font-bold">
    {@render children?.()}
  </th>
</tr>
