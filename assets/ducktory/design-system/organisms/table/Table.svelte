<script lang="ts" module>
  export interface TableColumn {
    label: string
    align?: 'left' | 'right'
    width?: number
    singleLine?: boolean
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
    scrollsWhenNarrow?: boolean
  }

  let { label, columns, scrollsWhenNarrow = false, class: className, children, ...rest }: Props = $props()

  setContext('table-width', () => columns.length)
</script>

<div role="region" aria-label={label} tabindex="0" class={cn('max-w-full overflow-x-auto', surfaceClasses.frame)}>
  <table class={cn('w-full border-collapse text-left text-body', scrollsWhenNarrow && 'min-w-3xl', className)} {...rest}>
    <thead class="bg-card">
      <tr>
        {#each columns as column (column.label)}
          <th
            scope="col"
            class={cn('border-b-2 border-sand-200 px-4 py-2.5 text-xs font-semibold tracking-wide text-muted-foreground uppercase', column.align === 'right' && 'text-right', column.singleLine && 'whitespace-nowrap')}
            style:width={column.width ? `${column.width}%` : undefined}
          >
            {column.label}
          </th>
        {/each}
      </tr>
    </thead>
    {@render children?.()}
  </table>
</div>
