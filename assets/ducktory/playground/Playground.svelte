<script lang="ts">
  import type { Live } from 'live_svelte'
  import { Logo, Tabs, TabsList, TabsPanel, TabsTab } from '../design-system'
  import type { WorkOrder } from '../views/WorkOrders.svelte'
  import BrandBoard from './BrandBoard.svelte'
  import ComponentGallery from './ComponentGallery.svelte'
  import ViewGallery from './ViewGallery.svelte'

  interface Props {
    workOrders: WorkOrder[]
    events: string[]
    live?: Live
  }

  let { workOrders, events, live }: Props = $props()
</script>

<main class="mx-auto flex max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8">
  <Tabs defaultValue="brand" class="gap-6">
    <header class="flex flex-wrap items-center justify-between gap-4">
      <Logo class="text-[1.75rem]" />
      <TabsList aria-label="Playground">
        <TabsTab value="brand">Brand</TabsTab>
        <TabsTab value="components">Components</TabsTab>
        <TabsTab value="views">Views</TabsTab>
      </TabsList>
    </header>
    <TabsPanel value="brand"><BrandBoard /></TabsPanel>
    <TabsPanel value="components"><ComponentGallery /></TabsPanel>
    <TabsPanel value="views">
      <ViewGallery
        {workOrders}
        {events}
        onComplete={(id) => live?.pushEvent('complete', { id })}
        onCancel={(id) => live?.pushEvent('cancel', { id })}
      />
    </TabsPanel>
  </Tabs>
</main>
