<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import type { RevisionCardProps } from './RevisionCard.svelte'
  import type { Station } from './StationDrawer.svelte'
  import FloorSummary, { type FloorEdit, type FloorSummaryProps } from './FloorSummary.svelte'

  let { floor, revision, station, edit, live }: { floor: FloorSummaryProps; revision: RevisionCardProps; station: Station | null; edit: FloorEdit | null; live?: Live } = $props()
</script>

<FloorSummary
  {floor}
  {revision}
  {station}
  {edit}
  onMoreRevisions={() => live?.pushEvent('more_revisions', {})}
  onCloseStation={() => live?.pushEvent('close_station', {})}
  onEdit={() => live?.pushEvent('open_edit', {})}
  onClose={() => live?.pushEvent('close_edit', {})}
  onChange={(values) => live?.pushEvent('change_floor', { floor: values })}
  onSave={(values) => reply(live, 'save_floor', { floor: values })}
  onAskDelete={() => live?.pushEvent('ask_delete', {})}
  onKeep={() => live?.pushEvent('keep_floor', {})}
  onDelete={() => reply(live, 'delete_floor')}
/>
