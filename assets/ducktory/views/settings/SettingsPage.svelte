<script lang="ts">
  import type { Live } from 'live_svelte'
  import Settings, { type ExtensionRow } from './Settings.svelte'

  let { extensions, editable, live }: { extensions: ExtensionRow[]; editable: boolean; live?: Live } = $props()
</script>

<Settings {extensions} {editable} onSetEnabled={(identifier, enabled) => live?.pushEvent('set_enabled', { identifier, enabled })} />
