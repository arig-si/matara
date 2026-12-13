<script lang="ts">
  import WorkOrders, { type WorkOrder } from '../views/WorkOrders.svelte'
  import Panel from './Panel.svelte'

  interface Props {
    workOrders: WorkOrder[]
    events: string[]
    onCancel: (id: string) => void
    onComplete: (id: string) => void
  }

  let { workOrders, events, onCancel, onComplete }: Props = $props()
</script>

<div class="grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-[minmax(0,1fr)_18rem]">
  <Panel label="WorkOrders view">
    <WorkOrders {workOrders} {onComplete} {onCancel} />
  </Panel>
  <Panel label="Events out">
    <p class="mb-3 text-sm text-muted-foreground">Sent with <code class="font-mono">live.pushEvent</code>, received by the LiveView.</p>
    <ol class="flex flex-col gap-1 font-mono text-sm">
      {#each events as entry, i (i)}
        <li>{entry}</li>
      {:else}
        <li class="text-muted-foreground">Nothing yet. Press a button.</li>
      {/each}
    </ol>
  </Panel>
</div>
