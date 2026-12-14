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
    AttentionText,
    Button,
    EmptyState,
    Link,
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
    { label: 'Default Revision', align: 'right' as const, holds: 'value' as const },
    { label: 'Revisions', align: 'right' as const, holds: 'value' as const },
    { label: 'Stations', align: 'right' as const, holds: 'value' as const },
    { label: 'Open Work Orders', holds: 'value' as const },
    { label: 'Last Work Order', holds: 'value' as const },
  ]

  keepFocus(() => floors.map((floor) => floor.id).join())
</script>

{#snippet loadMore()}
  <Button variant="outline" size="sm" onclick={onLoadMore}>Load more Floors</Button>
{/snippet}

<Page width="wide" actions={more ? loadMore : undefined}>
  {#snippet header()}
    <PageHeader title="Floors" />
  {/snippet}

  {#if floors.length === 0}
    <EmptyState title="No Floors yet">
      <PromptForUserAgent opening="Create your first floor" prompt={firstFloorPrompt} />
    </EmptyState>
  {:else}
    <Table label="Floors" {columns}>
      <TableBody>
        {#each floors as floor (floor.id)}
          <TableRow id="floor-{floor.id}">
            <TableCell>
              <Link id="floor-link-{floor.id}" {...navigate(floor.href)}>{floor.name}</Link>
            </TableCell>
            <TableCell>{floor.defaultRevision ?? ''}</TableCell>
            <TableCell>{floor.revisions}</TableCell>
            <TableCell>{floor.stations}</TableCell>
            <TableCell>
              {floor.open}
              {#if floor.needsYou > 0}
                <AttentionText>· {floor.needsYou} need you</AttentionText>
              {/if}
            </TableCell>
            <TableCell>
              {#if floor.lastSubmitted}<Timestamp id="floor-submitted-{floor.id}" {...floor.lastSubmitted} />{/if}
            </TableCell>
          </TableRow>
        {/each}
      </TableBody>
    </Table>
  {/if}

</Page>
