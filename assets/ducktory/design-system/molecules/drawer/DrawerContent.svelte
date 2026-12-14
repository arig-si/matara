<script lang="ts">
  import type { ComponentProps, Snippet } from 'svelte'
  import { DrawerBackdrop, DrawerClose, DrawerContent as Base } from '@ui-sdk/svelte/drawer'
  import { XIcon } from '@lucide/svelte'
  import { surfaceClasses } from '../../atoms/surface/roles'
  import { cn, type Without } from '../../utils'
  import { getDrawerBlocksPage } from './context'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & { children?: Snippet }

  let { class: className, children, ...rest }: Props = $props()

  const blocksPage = getDrawerBlocksPage()
</script>

{#if blocksPage()}
  <DrawerBackdrop class="fixed inset-0 bg-ink/40" />
{/if}
<Base
  class={cn(
    surfaceClasses.popup,
    'm-0 flex flex-col p-0 outline-none',
    'data-[side=right]:h-dvh data-[side=right]:max-h-dvh data-[side=right]:w-[min(100vw,40rem)] data-[side=right]:rounded-r-none',
    'data-[side=left]:h-dvh data-[side=left]:max-h-dvh data-[side=left]:w-[min(100vw,40rem)] data-[side=left]:rounded-l-none',
    'data-[side=bottom]:max-h-[85dvh] data-[side=bottom]:w-full data-[side=bottom]:rounded-b-none',
    'data-[side=top]:max-h-[85dvh] data-[side=top]:w-full data-[side=top]:rounded-t-none',
    className as string,
  )}
  {...rest}
>
  <div class="min-h-0 flex-1 overflow-y-auto overscroll-contain p-6">
    {@render children?.()}
  </div>
  <DrawerClose
    aria-label="Close"
    class="absolute top-4 right-4 grid size-8 cursor-pointer place-items-center rounded-full bg-popover text-muted-foreground transition-colors hover:bg-accent hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring"
  >
    <XIcon class="size-4" aria-hidden="true" />
  </DrawerClose>
</Base>
