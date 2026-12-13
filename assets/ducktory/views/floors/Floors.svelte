<script lang="ts" module>
  export interface Floor {
    id: string
    href: string
    name: string
    defaultRevision: number | null
    revisions: number
    stations: number
    open: number
    needsYou: number
    lastSubmitted: { datetime: string; label: string; exact: string } | null
  }
</script>

<script lang="ts">
  import {
    Button,
    EmptyState,
    Page,
    PageHeader,
    Table,
    TableBody,
    TableCell,
    TableHead,
    TableHeaderCell,
    TableRow,
    Timestamp,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import { navigate } from '../shared/links'

  interface Props {
    floors: Floor[]
    more: boolean
    onLoadMore: () => void
  }

  let { floors, more, onLoadMore }: Props = $props()

  keepFocus(() => floors.map((floor) => floor.id).join())
</script>

<Page width="wide">
  {#snippet header()}
    <PageHeader title="Floors" />
  {/snippet}

  {#if floors.length === 0}
    <EmptyState title="No Floors yet">
      <p>Load your first Floor from the command line with <code class="font-mono">matara floor load &lt;directory&gt;</code>.</p>
      <p class="mt-2">
        <a class="font-semibold underline decoration-brand decoration-2 underline-offset-4" href="https://arig-si.github.io/getting-started/quickstart/">
          Load a Floor in the Ducktory quickstart
        </a>
      </p>
    </EmptyState>
  {:else}
    <Table label="Floors" class="min-w-3xl">
      <TableHead>
        <TableRow>
          <TableHeaderCell class="w-[30%]">Floor</TableHeaderCell>
          <TableHeaderCell align="right" class="whitespace-nowrap">Default Revision</TableHeaderCell>
          <TableHeaderCell align="right">Revisions</TableHeaderCell>
          <TableHeaderCell align="right">Stations</TableHeaderCell>
          <TableHeaderCell class="whitespace-nowrap">Open Work Orders</TableHeaderCell>
          <TableHeaderCell class="whitespace-nowrap">Last Work Order</TableHeaderCell>
        </TableRow>
      </TableHead>
      <TableBody>
        {#each floors as floor (floor.id)}
          <TableRow>
            <TableCell class="wrap-break-word">
              <a {...navigate(floor.href)} class="font-semibold underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink">{floor.name}</a>
            </TableCell>
            <TableCell align="right">{floor.defaultRevision ?? ''}</TableCell>
            <TableCell align="right">{floor.revisions}</TableCell>
            <TableCell align="right">{floor.stations}</TableCell>
            <TableCell class="whitespace-nowrap">
              {floor.open}
              {#if floor.needsYou > 0}
                <span class="text-sm font-semibold text-brand-strong">· {floor.needsYou} need you</span>
              {/if}
            </TableCell>
            <TableCell class="whitespace-nowrap">
              {#if floor.lastSubmitted}<Timestamp {...floor.lastSubmitted} />{/if}
            </TableCell>
          </TableRow>
        {/each}
      </TableBody>
    </Table>
  {/if}

  {#if more}
    <Button variant="outline" size="sm" class="self-start" onclick={onLoadMore}>Load more Floors</Button>
  {/if}
</Page>
