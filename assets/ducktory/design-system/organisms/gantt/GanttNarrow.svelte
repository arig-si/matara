<script lang="ts">
  import Badge from '../../atoms/badge/Badge.svelte'
  import DuckIcon from '../../atoms/duck-icon/DuckIcon.svelte'
  import { cn } from '../../utils'
  import GanttSegments from './GanttSegments.svelte'
  import type { GanttLayout, GanttStatus, GanttTask, PlacedGap, PlacedLane, PlacedTask } from './layout'

  interface Props {
    layout: GanttLayout
    selectedId: string | null
    laneIcons: boolean
    windowMinutes: number
    describe: (task: PlacedTask, laneName: string) => string
    describeLane: (lane: PlacedLane) => string
    onTaskSelect?: (task: GanttTask) => void
  }

  let { layout, selectedId, laneIcons, windowMinutes, describe, describeLane, onTaskSelect }: Props = $props()

  const statusClass: Record<GanttStatus, string> = {
    todo: 'border-2 border-ink bg-popover',
    doing: 'bg-brand',
    done: 'bg-ink',
  }

  let strip = $state<HTMLDivElement>()
  let scroller = $state<HTMLDivElement>()
  let start = $state(0)
  let press: { x: number; grab: number; dragged: boolean } | null = null
  let opened = false

  const windowWidth = $derived(windowMinutes * layout.pxPerMinute)
  const total = $derived(layout.timeWidth)
  const pitch = $derived(Math.max(2, Math.min(4, Math.floor(80 / Math.max(layout.lanes.length, 1)))))
  const share = (value: number) => `${(value / total) * 100}%`
  const scaled = (value: number) => `calc(${value} * 100cqw / ${windowWidth})`

  type Entry = { gap: PlacedGap } | { lane: PlacedLane; from: number; to: number }

  const entries = $derived.by(() => {
    const result: Entry[] = []
    const pending = [...layout.gaps]
    for (const lane of layout.lanes) {
      const from = lane.tasks.length ? Math.min(...lane.tasks.map((t) => t.x)) : 0
      const to = lane.tasks.length ? Math.max(...lane.tasks.map((t) => t.x + t.width)) : 0
      while (pending.length && lane.tasks.length && pending[0].x <= from) result.push({ gap: pending.shift()! })
      result.push({ lane, from, to })
    }
    for (const gap of pending) result.push({ gap })
    return result
  })

  const perUnit = () => (scroller ? scroller.clientWidth / windowWidth : 0)

  function follow() {
    if (perUnit()) start = scroller!.scrollLeft / perUnit()
  }

  function moveTo(windowStart: number, behavior: ScrollBehavior = 'instant') {
    scroller?.scrollTo({ left: windowStart * perUnit(), behavior })
  }

  function openAtNow() {
    if (opened || !layout.now || !perUnit()) return
    opened = true
    moveTo(layout.now.x - windowWidth * 0.75)
    follow()
  }

  $effect(() => {
    if (!scroller) return
    const observer = new ResizeObserver(() => {
      openAtNow()
      follow()
    })
    observer.observe(scroller)
    return () => observer.disconnect()
  })

  function positionAt(clientX: number) {
    const rect = strip!.getBoundingClientRect()
    return Math.max(0, Math.min(1, (clientX - rect.left) / rect.width)) * total
  }

  function pointerDown(event: PointerEvent) {
    const u = positionAt(event.clientX)
    const onWindow = u >= start && u <= start + windowWidth
    press = { x: event.clientX, grab: onWindow ? u - start : windowWidth / 2, dragged: false }
  }

  function pointerMove(event: PointerEvent) {
    if (!press || (!press.dragged && Math.abs(event.clientX - press.x) < 4)) return
    if (!press.dragged) strip!.setPointerCapture(event.pointerId)
    press.dragged = true
    moveTo(positionAt(event.clientX) - press.grab)
  }

  function pointerUp(event: PointerEvent) {
    if (press && !press.dragged) moveTo(positionAt(event.clientX) - windowWidth / 2, 'smooth')
    press = null
  }
</script>

<div>
  <div class="sticky top-0 z-20 border-b-2 border-sand-200 bg-card px-2 pt-2 pb-2.5">
    <div class="flex justify-between pb-1.5 text-xs tabular-nums">
      <b>{layout.timeAt(start, 'start')}</b>
      <span class="text-muted-foreground">{windowMinutes} min window</span>
      <b>{layout.timeAt(Math.min(start + windowWidth, total), 'end')}</b>
    </div>
    <div
      bind:this={strip}
      class="relative cursor-pointer touch-pan-y py-[3px] select-none"
      aria-hidden="true"
      onpointerdown={pointerDown}
      onpointermove={pointerMove}
      onpointerup={pointerUp}
      onpointercancel={() => (press = null)}
    >
      {#each layout.gaps as gap (gap.x)}
        <div class="absolute inset-y-0 bg-sand-300" style:left={share(gap.x)} style:width={share(gap.width)}></div>
      {/each}
      {#each layout.lanes as { lane, tasks } (lane.id)}
        <div class="relative" style:height="{pitch}px">
          {#each tasks as placed (placed.task.id)}
            <div
              class={cn(
                'absolute top-0 min-w-px overflow-hidden',
                placed.segments ? 'bg-sand-400' : statusClass[placed.task.status ?? 'todo'],
              )}
              style:height="{Math.max(1, pitch - 1)}px"
              style:left={share(placed.x)}
              style:width={share(placed.width)}
            >
              {#if placed.segments}
                <GanttSegments
                  compact
                  segments={placed.segments.map((s) => ({
                    kind: s.kind,
                    left: `${(s.x / placed.width) * 100}%`,
                    width: `${(s.width / placed.width) * 100}%`,
                  }))}
                />
              {/if}
            </div>
          {/each}
        </div>
      {/each}
      {#if layout.now}
        <div class="absolute inset-y-0 w-0.5 bg-ink" style:left={share(layout.now.x)}></div>
      {/if}
      <div
        class="absolute inset-y-0 min-w-3.5 cursor-grab rounded-sm border-2 border-ink bg-ink/10"
        style:left={share(start)}
        style:width={share(windowWidth)}
      ></div>
    </div>
  </div>

  <div class="[container-type:inline-size]">
    <div bind:this={scroller} class="overflow-x-auto overscroll-x-contain" onscroll={follow}>
      <div class="relative" style:width={scaled(total)}>
        {#each layout.gaps as gap (gap.x)}
          <div class="pointer-events-none absolute inset-y-0 bg-sand-100" style:left={scaled(gap.x)} style:width={scaled(gap.width)} aria-hidden="true"></div>
        {/each}
        {#each entries as entry ('gap' in entry ? `gap-${entry.gap.x}` : entry.lane.lane.id)}
          {#if 'gap' in entry}
            <div class="border-y border-dashed border-sand-400 bg-sand-100" aria-hidden="true">
              <div class="sticky left-0 w-[100cqw] p-2 text-center text-xs text-muted-foreground">
                {entry.gap.duration} · {entry.gap.reason}
              </div>
            </div>
          {:else}
            {@const { lane, tasks } = entry.lane}
            <svelte:element
              this={lane.link ? 'a' : 'div'}
              {...lane.link ?? {}}
              role={lane.link ? undefined : 'group'}
              aria-label={lane.link ? describeLane(entry.lane) : lane.name}
              aria-current={lane.link && lane.selected ? 'true' : undefined}
              class={cn(
                'block border-b border-sand-200 pt-2.5 pb-2 text-foreground no-underline focus-visible:-outline-offset-2',
                lane.selected && 'bg-sand-200',
              )}
            >
              <span
                class={cn(
                  'sticky left-0 z-[11] flex w-[100cqw] items-baseline gap-2 border-l-4 border-l-transparent bg-background px-2',
                  lane.selected && 'border-l-ink bg-sand-200',
                )}
              >
                {#if laneIcons}<DuckIcon mood={lane.mood} class="h-4 w-auto shrink-0 self-center" />{/if}
                <span class={cn('min-w-0 flex-1 text-sm leading-snug font-semibold [overflow-wrap:anywhere]', lane.selected && 'font-bold')}>
                  {lane.name}
                </span>
                {#if lane.detail}<span class="shrink-0 text-xs text-muted-foreground">{lane.detail}</span>{/if}
                {#if lane.mark}<Badge variant="outline" class="shrink-0">{lane.mark}</Badge>{/if}
              </span>
              <span class="relative mt-1.5 block h-6">
                {#each tasks as placed (placed.task.id)}
                  <svelte:element
                    this={lane.link ? 'span' : 'button'}
                    {...lane.link ? {} : { type: 'button' as const }}
                    role={lane.link ? 'presentation' : 'button'}
                    aria-label={lane.link ? undefined : describe(placed, lane.name)}
                    aria-pressed={lane.link ? undefined : selectedId === placed.task.id}
                    class={cn(
                      'absolute top-0.5 block h-5 min-w-0.5 overflow-hidden rounded-sm p-0',
                      placed.segments ? 'border border-sand-500 bg-sand-200' : statusClass[placed.task.status ?? 'todo'],
                      selectedId === placed.task.id && 'ring-2 ring-ink',
                    )}
                    style="left:{scaled(placed.x)};width:{scaled(placed.width)}"
                    onclick={() => onTaskSelect?.(placed.task)}
                  >
                    {#if placed.segments}
                      <GanttSegments
                        segments={placed.segments.map((s) => ({ kind: s.kind, left: scaled(s.x), width: scaled(s.width) }))}
                      />
                    {/if}
                  </svelte:element>
                {/each}
                <span class="pointer-events-none sticky left-0 block h-full w-[100cqw]">
                  {#if tasks.length && entry.from < start}
                    <i class="arrow-left absolute top-1.5 left-0 h-3 w-[5px] bg-ink"></i>
                  {/if}
                  {#if tasks.length && entry.to > start + windowWidth}
                    <i class="arrow-right absolute top-1.5 right-0 h-3 w-[5px] bg-ink"></i>
                  {/if}
                </span>
              </span>
            </svelte:element>
          {/if}
        {/each}
        {#if layout.now}
          <div class="pointer-events-none absolute inset-y-0 z-10 w-0.5 -translate-x-full bg-ink" style:left={scaled(layout.now.x)} aria-hidden="true">
            <span class="absolute right-0 bottom-0 bg-card px-1 text-xs font-bold">now</span>
          </div>
        {/if}
      </div>
    </div>
  </div>
</div>

<style>
  .arrow-left {
    clip-path: polygon(0 50%, 100% 0, 100% 100%);
  }
  .arrow-right {
    clip-path: polygon(0 0, 100% 50%, 0 100%);
  }
</style>
