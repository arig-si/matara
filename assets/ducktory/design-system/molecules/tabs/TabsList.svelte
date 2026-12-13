<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { TabsIndicator, TabsList as Base } from '@ui-sdk/svelte/tabs'
  import { cn, type Without } from '../../utils'

  let { class: className, children: content, ...rest }: Without<ComponentProps<typeof Base>, 'render'> = $props()
</script>

<Base class={cn('relative inline-flex w-fit items-center gap-1 rounded-full bg-sand-200 p-1', className as string)} {...rest}>
  {#snippet children(state)}
    <TabsIndicator
      class="absolute top-(--active-tab-top) left-(--active-tab-left) z-0 h-(--active-tab-height) w-(--active-tab-width) rounded-full bg-ink shadow-sm transition-[left,width] duration-200 ease-out not-data-visible:hidden motion-reduce:transition-none"
    />
    {@render content?.(state)}
  {/snippet}
</Base>
