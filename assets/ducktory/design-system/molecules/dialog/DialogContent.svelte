<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { DialogBackdrop, DialogClose, DialogContent as Base } from '@ui-sdk/svelte/dialog'
  import { XIcon } from '@lucide/svelte'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & {
    children?: import('svelte').Snippet
    /** Show the corner close button. */
    showClose?: boolean
  }

  let { class: className, children, showClose = true, ...rest }: Props = $props()
</script>

<DialogBackdrop
  class="fixed inset-0 z-50 bg-ink/40 backdrop-blur-[2px] transition-opacity duration-200 data-starting-style:opacity-0 data-ending-style:opacity-0 motion-reduce:transition-none"
/>
<Base
  class={cn(
    'fixed top-1/2 left-1/2 z-50 m-0 flex max-h-[calc(100dvh-2rem)] w-[calc(100vw-2rem)] max-w-md -translate-x-1/2 -translate-y-1/2 flex-col gap-5 overflow-y-auto',
    'rounded-xl border-2 border-ink bg-card p-6 text-card-foreground shadow-lg outline-none',
    'transition-[opacity,scale] duration-200 data-starting-style:scale-95 data-starting-style:opacity-0 data-ending-style:scale-95 data-ending-style:opacity-0 motion-reduce:transition-none',
    className as string,
  )}
  {...rest}
>
  {@render children?.()}
  {#if showClose}
    <DialogClose
      aria-label="Close"
      class="absolute top-4 right-4 grid size-8 cursor-pointer place-items-center rounded-full text-muted-foreground transition-colors hover:bg-accent hover:text-foreground focus-visible:outline-2 focus-visible:outline-ring"
    >
      <XIcon class="size-4" aria-hidden="true" />
    </DialogClose>
  {/if}
</Base>
