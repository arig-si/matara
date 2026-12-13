<script lang="ts" module>
  import type { Moment } from '../../design-system'

  export interface Floor {
    id: string
    href: string
    name: string
    defaultRevision: number | null
    revisions: number
    stations: number
    open: number
    needsYou: number
    lastSubmitted: Moment | null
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
    TableRow,
    Timestamp,
  } from '../../design-system'
  import { keepFocus } from '../shared/keepFocus.svelte'
  import { navigate } from '../shared/links'
  import PromptForUserAgent from '../shared/PromptForUserAgent.svelte'

  interface Props {
    floors: Floor[]
    more: boolean
    onLoadMore: () => void
  }

  let { floors, more, onLoadMore }: Props = $props()

  const firstFloorPrompt =
    'Help me build my first ducktory.ai floor. Read about Ducktory at `https://ducktory.ai/llms.txt`. Use your memory and knowledge about me to guide me through the process.'

  const columns = [
    { label: 'Floor', class: 'w-[30%]' },
    { label: 'Default Revision', align: 'right' as const, class: 'whitespace-nowrap' },
    { label: 'Revisions', align: 'right' as const },
    { label: 'Stations', align: 'right' as const },
    { label: 'Open Work Orders', class: 'whitespace-nowrap' },
    { label: 'Last Work Order', class: 'whitespace-nowrap' },
  ]

  keepFocus(() => floors.map((floor) => floor.id).join())
</script>

<Page width="wide">
  {#snippet header()}
    <PageHeader title="Floors" />
  {/snippet}

  {#if floors.length === 0}
    <EmptyState title="No Floors yet">
      <PromptForUserAgent opening="Create your first floor" prompt={firstFloorPrompt} />
    </EmptyState>
  {:else}
    <Table label="Floors" {columns} class="min-w-3xl">
      <TableBody>
        {#each floors as floor (floor.id)}
          <TableRow id="floor-{floor.id}">
            <TableCell class="wrap-break-word">
              <a id="floor-link-{floor.id}" {...navigate(floor.href)} class="font-semibold underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink">{floor.name}</a>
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
              {#if floor.lastSubmitted}<Timestamp id="floor-submitted-{floor.id}" {...floor.lastSubmitted} />{/if}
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
