<script lang="ts">
  import { useLiveNavigation, type Live } from 'live_svelte'
  import { Logo, Tabs, TabsList, TabsPanel, TabsTab } from '../design-system'
  import type { WorkOrder } from '../views/WorkOrders.svelte'
  import BrandBoard from './BrandBoard.svelte'
  import ComponentGallery from './ComponentGallery.svelte'
  import PatternGallery from './PatternGallery.svelte'
  import PlumbingDemo from './PlumbingDemo.svelte'
  import type { ComponentProps } from 'svelte'
  import ViewGallery from './ViewGallery.svelte'

  interface Props {
    workOrders: WorkOrder[]
    events: string[]
    tab: string
    plumbing: Pick<ComponentProps<typeof PlumbingDemo>, 'form' | 'submitNow' | 'items' | 'selected'>
    live?: Live
  }

  let { workOrders, events, tab, plumbing, live }: Props = $props()

  const { patch } = useLiveNavigation()
  const showTab = (value: string | null) => patch(`/dev/playground?tab=${value}`)
</script>

<div class="mx-auto flex max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8">
  <Tabs bind:value={() => tab, showTab} class="gap-6">
    <header class="flex flex-wrap items-center justify-between gap-4">
      <Logo class="text-[1.75rem]" />
      <TabsList aria-label="Playground">
        <TabsTab value="brand">Brand</TabsTab>
        <TabsTab value="components">Components</TabsTab>
        <TabsTab value="views">Views</TabsTab>
        <TabsTab value="plumbing">Plumbing</TabsTab>
      </TabsList>
    </header>
    <TabsPanel value="brand"><BrandBoard /></TabsPanel>
    <TabsPanel value="components" class="flex flex-col gap-4">
      <ComponentGallery />
      <PatternGallery />
    </TabsPanel>
    <TabsPanel value="views">
      <ViewGallery
        {workOrders}
        {events}
        onComplete={(id) => live?.pushEvent('complete', { id })}
        onCancel={(id) => live?.pushEvent('cancel', { id })}
      />
    </TabsPanel>
    <TabsPanel value="plumbing">
      <PlumbingDemo
        {...plumbing}
        onValidate={(values) => live?.pushEvent('validate_pond', { pond: values })}
        onSubmit={(values) => live?.pushEvent('submit_pond', { pond: values })}
        onFlash={(kind) => live?.pushEvent('flash', { kind })}
        onClose={() => patch('/dev/playground?tab=plumbing')}
      />
    </TabsPanel>
  </Tabs>
</div>
