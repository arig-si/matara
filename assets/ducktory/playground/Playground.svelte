<script lang="ts">
  import type { Live } from 'live_svelte'
  import type { ComponentProps } from 'svelte'
  import { Logo, buttonVariants } from '../design-system'
  import { patch } from '../views/shared/links'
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

  const tabs = [
    { value: 'brand', label: 'Brand' },
    { value: 'components', label: 'Components' },
    { value: 'views', label: 'Views' },
  ]
</script>

<div class="mx-auto flex max-w-6xl flex-col gap-6 px-4 py-8 sm:px-8">
  <header class="flex flex-wrap items-center justify-between gap-4 text-base">
    <Logo class="text-[1.75rem]" />
    <nav aria-label="Playground" class="flex gap-2">
      {#each tabs as entry (entry.value)}
        <a
          {...patch(`/dev/playground?tab=${entry.value}`)}
          aria-current={tab === entry.value ? 'page' : undefined}
          class={buttonVariants({ variant: tab === entry.value ? 'primary' : 'outline', size: 'sm' })}>{entry.label}</a
        >
      {/each}
    </nav>
  </header>

  {#if tab === 'brand'}
    <BrandBoard />
  {:else if tab === 'components'}
    <ComponentGallery />
    <PatternGallery />
  {:else}
    <ViewGallery
      {...views}
      onLoadMore={() => live?.pushEvent('more', {})}
      onReorder={() => live?.pushEvent('reorder', {})}
      onFlash={(kind) => live?.pushEvent('flash', { kind })}
    />
  {/if}
</div>
