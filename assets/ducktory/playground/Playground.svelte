<script lang="ts">
  import { useLiveNavigation, type Live } from 'live_svelte'
  import type { ComponentProps } from 'svelte'
  import { Logo, Tabs, TabsList, TabsPanel, TabsTab } from '../design-system'
  import BrandBoard from './BrandBoard.svelte'
  import ComponentGallery from './ComponentGallery.svelte'
  import PatternGallery from './PatternGallery.svelte'
  import ViewGallery from './ViewGallery.svelte'

  type Views = Pick<ComponentProps<typeof ViewGallery>, 'page' | 'empty' | 'opened' | 'orders' | 'floors' | 'more'>

  interface Props extends Views {
    tab: string
    live?: Live
  }

  let { tab, live, ...views }: Props = $props()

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
      </TabsList>
    </header>
    <TabsPanel value="brand"><BrandBoard /></TabsPanel>
    <TabsPanel value="components" class="flex flex-col gap-4">
      <ComponentGallery />
      <PatternGallery />
    </TabsPanel>
    <TabsPanel value="views">
      <ViewGallery
        {...views}
        onLoadMore={() => live?.pushEvent('more', {})}
        onReorder={() => live?.pushEvent('reorder', {})}
        onFlash={(kind) => live?.pushEvent('flash', { kind })}
      />
    </TabsPanel>
  </Tabs>
</div>
