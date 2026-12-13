<script lang="ts">
  import { PauseIcon } from '@lucide/svelte'
  import { cn } from '../../utils'
  import type { GanttSegmentKind } from './layout'

  interface Props {
    segments: { kind: GanttSegmentKind; left: string; width: string }[]
    compact?: boolean
  }

  let { segments, compact = false }: Props = $props()

  const order: GanttSegmentKind[] = ['working', 'needs-you', 'on-hold']
  const sorted = $derived([...segments].sort((a, b) => order.indexOf(a.kind) - order.indexOf(b.kind)))
  const kindClass: Record<GanttSegmentKind, string> = {
    working: 'bg-ink',
    'needs-you': 'bg-brand',
    'on-hold': 'on-hold bg-popover',
  }
</script>

{#each sorted as segment, i (i)}
  <span
    data-segment={segment.kind}
    class={cn(
      'pointer-events-none absolute inset-y-0 flex min-w-px items-center justify-center overflow-hidden',
      kindClass[segment.kind],
      !compact && segment.kind === 'needs-you' && 'border-2 border-ink',
      !compact && segment.kind === 'on-hold' && 'border-2 border-dashed border-ink',
    )}
    style:left={segment.left}
    style:width={segment.width}
  >
    {#if !compact && segment.kind === 'on-hold'}
      <span class="flex shrink-0 rounded-sm bg-popover p-px text-ink"><PauseIcon class="size-3" /></span>
    {/if}
  </span>
{/each}

<style>
  .on-hold {
    background-image: repeating-linear-gradient(135deg, var(--dt-neutral-700) 0 2px, transparent 2px 6px);
  }
</style>
