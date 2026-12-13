<script lang="ts">
  import type { Snippet } from 'svelte'
  import { Drawer, DrawerBackdrop, DrawerClose, DrawerContent, DrawerDescription, DrawerTitle } from '@ui-sdk/svelte/drawer'
  import { XIcon } from '@lucide/svelte'
  import { cn } from '../../utils'

  interface Props {
    open: boolean
    title: string
    description?: string
    onClose: () => void
    class?: string
    children?: Snippet
  }

  let { open, title, description, onClose, class: className, children }: Props = $props()
</script>

<Drawer
  side="right"
  driver="pointer"
  bind:open={() => open, (next) => { if (!next) onClose() }}
>
  <DrawerBackdrop class="fixed inset-0 bg-ink/40" />
  <DrawerContent
    initialFocus="content"
    class={cn('flex h-full w-[min(34rem,100vw)] flex-col border-l-2 border-ink bg-card text-card-foreground shadow-lg outline-none', className)}
  >
    <header class="flex items-start gap-3 border-b-2 border-sand-200 p-5">
      <div class="min-w-0 flex-1">
        <DrawerTitle class="font-display text-xl leading-tight font-bold wrap-anywhere">{title}</DrawerTitle>
        {#if description}<DrawerDescription class="text-sm text-muted-foreground">{description}</DrawerDescription>{/if}
      </div>
      <DrawerClose aria-label="Close" class="grid size-8 shrink-0 cursor-pointer place-items-center rounded-full text-muted-foreground hover:bg-accent hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring">
        <XIcon class="size-4" aria-hidden="true" />
      </DrawerClose>
    </header>
    <div class="flex min-h-0 flex-1 flex-col gap-5 overflow-y-auto p-5" data-drawer-no-drag>
      {@render children?.()}
    </div>
  </DrawerContent>
</Drawer>
