<script lang="ts">
  import type { Snippet } from 'svelte'
  import DuckIcon from '../../atoms/duck-icon/DuckIcon.svelte'
  import { surfaceClasses } from '../../atoms/surface/roles'
  import { cn } from '../../utils'

  interface Props {
    title: string
    class?: string
    children?: Snippet
  }

  let { title, class: className, children }: Props = $props()
</script>

<div data-slot="empty-state" class={cn('flex flex-col items-center gap-medium px-6 py-10 text-center', surfaceClasses.placeholder, className)}>
  <DuckIcon mood="sleepy" class="w-14" />
  <h2 class="font-display text-lg font-bold">{title}</h2>
  {#if children}<div class="max-w-md text-body text-muted-foreground">{@render children()}</div>{/if}
</div>
