<script lang="ts">
  import type { Snippet } from 'svelte'
  import DuckIcon from '../../atoms/duck-icon/DuckIcon.svelte'
  import { cn } from '../../utils'

  interface Props {
    title: string
    class?: string
    children?: Snippet
  }

  let { title, class: className, children }: Props = $props()
</script>

<div data-slot="empty-state" class={cn('flex flex-col items-center gap-3 rounded-xl border-2 border-dashed border-sand-300 px-6 py-10 text-center', className)}>
  <DuckIcon mood="sleepy" class="w-14" />
  <h2 class="font-display text-lg font-bold">{title}</h2>
  {#if children}<div class="max-w-md text-[0.9375rem] text-muted-foreground">{@render children()}</div>{/if}
</div>
