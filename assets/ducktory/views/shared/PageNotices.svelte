<script lang="ts">
  import { useLiveConnection, type Live } from 'live_svelte'
  import { ScreenNotice, Toaster, toast } from '../../design-system'

  interface Props {
    flash: { info?: string; error?: string }
    live?: Live
  }

  let { flash, live }: Props = $props()

  const connection = useLiveConnection()

  $effect(() => {
    const { info, error } = flash
    if (info) {
      toast.success(info)
      live?.pushEvent('lv:clear-flash', { key: 'info' })
    }
    if (error) {
      toast.error(error, { duration: Infinity })
      live?.pushEvent('lv:clear-flash', { key: 'error' })
    }
  })
</script>

{#if !connection.connected}
  <ScreenNotice tone="warning" title="Connection lost">Reconnecting…</ScreenNotice>
{/if}
<Toaster />
