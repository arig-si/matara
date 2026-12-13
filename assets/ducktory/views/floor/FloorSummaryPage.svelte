<script lang="ts">
  import type { Live } from 'live_svelte'
  import { reply } from '../shared/reply'
  import FloorSummary, { type FloorEdit, type FloorSummaryProps } from './FloorSummary.svelte'

  let { floor, edit, live }: { floor: FloorSummaryProps; edit: FloorEdit | null; live?: Live } = $props()
</script>

<FloorSummary
  {floor}
  {edit}
  onEdit={() => live?.pushEvent('open_edit', {})}
  onClose={() => live?.pushEvent('close_edit', {})}
  onChange={(values) => live?.pushEvent('change_floor', { floor: values })}
  onSave={(values) => reply(live, 'save_floor', { floor: values })}
  onAskDelete={() => live?.pushEvent('ask_delete', {})}
  onKeep={() => live?.pushEvent('keep_floor', {})}
  onDelete={() => reply(live, 'delete_floor')}
/>
