<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import type { RevisionCardProps } from './RevisionCard.svelte'
  import FloorSummary, { type FloorEdit, type FloorSummaryProps } from './FloorSummary.svelte'

  let { floor, revision, edit, live }: { floor: FloorSummaryProps; revision: RevisionCardProps; edit: FloorEdit | null; live?: Live } = $props()
</script>

<FloorSummary
  {floor}
  {revision}
  {edit}
  onMoreRevisions={() => live?.pushEvent('more_revisions', {})}
  onEdit={() => live?.pushEvent('open_edit', {})}
  onClose={() => live?.pushEvent('close_edit', {})}
  onChange={(values) => live?.pushEvent('change_floor', { floor: values })}
  onSave={(values) => reply(live, 'save_floor', { floor: values })}
  onAskDelete={() => live?.pushEvent('ask_delete', {})}
  onKeep={() => live?.pushEvent('keep_floor', {})}
  onDelete={() => reply(live, 'delete_floor')}
/>
