<script lang="ts" module>
  export interface TableColumn {
    label: string
    align?: 'left' | 'right'
    class?: string
  }
</script>

<script lang="ts">
  import { setContext } from 'svelte'
  import type { HTMLTableAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLTableAttributes {
    label: string
    columns: TableColumn[]
  }

  let { label, columns, class: className, children, ...rest }: Props = $props()

  setContext('table-width', () => columns.length)
</script>

<div role="region" aria-label={label} tabindex="0" class="max-w-full overflow-x-auto rounded-xl border-2 border-sand-200 bg-background">
  <table class={cn('w-full border-collapse text-left text-[0.9375rem]', className)} {...rest}>
    <thead class="bg-card">
      <tr>
        {#each columns as column (column.label)}
          <th
            scope="col"
            class={cn('border-b-2 border-sand-200 px-4 py-2.5 text-xs font-semibold tracking-wide text-muted-foreground uppercase', column.align === 'right' && 'text-right', column.class)}
          >
            {column.label}
          </th>
        {/each}
      </tr>
    </thead>
    {@render children?.()}
  </table>
</div>
