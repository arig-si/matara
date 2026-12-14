<script lang="ts" module>
  export interface TableColumn {
    label: string
    align?: 'left' | 'right'
    holds?: 'value'
    class?: string
  }
</script>

<script lang="ts">
  import { setContext } from 'svelte'
  import type { HTMLTableAttributes } from 'svelte/elements'
  import { surfaceClasses } from '../../atoms/surface/roles'
  import { cn } from '../../utils'

  interface Props extends HTMLTableAttributes {
    label: string
    columns: TableColumn[]
  }

  let { label, columns, class: className, children, ...rest }: Props = $props()

  const readableColumnRem = 8

  setContext('table-columns', () => columns)
</script>

<div role="region" aria-label={label} tabindex="0" class={cn('max-w-full overflow-x-auto', surfaceClasses.table)}>
  <table class={cn('w-full border-collapse text-left text-body', className)} style:min-width="{columns.length * readableColumnRem}rem" {...rest}>
    <thead class="bg-card">
      <tr>
        {#each columns as column (column.label)}
          <th
            scope="col"
            class={cn('border-b-2 border-sand-200 px-4 py-2.5 text-xs font-semibold tracking-wide text-muted-foreground uppercase', column.align === 'right' && 'text-right', column.holds === 'value' && 'whitespace-nowrap', column.class)}
          >
            {column.label}
          </th>
        {/each}
      </tr>
    </thead>
    {@render children?.()}
  </table>
</div>
