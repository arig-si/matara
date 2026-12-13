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

  let root = $state<HTMLDivElement>()
  let head = $state<HTMLDivElement>()
  let strip = $state<HTMLDivElement>()
  let list = $state<HTMLDivElement>()
  let start = $state(0)
  let grab: number | null = null
  let frame = 0
  let target = 0
  let last = 0

  const windowWidth = $derived(windowMinutes * layout.pxPerMinute)
  const lead = $derived(windowWidth / 12)
  const total = $derived(layout.timeWidth)
  const pitch = $derived(Math.max(2, Math.min(4, Math.floor(80 / Math.max(layout.lanes.length, 1)))))
  const share = (value: number) => `${(value / total) * 100}%`
  const scaled = (value: number) => `calc(${value} * 100cqw / ${windowWidth})`
  const shifted = (value: number) => `calc((${value} - var(--gantt-window-start)) * 100cqw / ${windowWidth})`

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

  const clamp = (value: number) => Math.max(0, Math.min(total - windowWidth * 0.2, value))
  const visible = () => !!root && root.offsetParent !== null

  function geometry() {
    const rows = Array.from(list!.querySelectorAll<HTMLElement>('[data-gantt-row]'))
    const tops = rows.map((row) => row.getBoundingClientRect().top + window.scrollY)
    let running = 0
    const starts = rows.map((row) => (running = Math.max(running, Number(row.dataset.from))))
    const pin = (parseFloat(getComputedStyle(head!).top) || 0) + head!.offsetHeight
    const first = tops[0] ?? 0
    const final = tops[tops.length - 1] ?? 0
    const maxScroll = document.documentElement.scrollHeight - window.innerHeight
    const reach = maxScroll + pin
    const ratio = reach < final && reach > first ? (final - first) / (reach - first) : 1
    return { tops, starts, pin, first, ratio, maxScroll }
  }

  function startAt(g: ReturnType<typeof geometry>, scrollY: number) {
    if (!g.tops.length) return 0
    const q = g.first + (scrollY + g.pin - g.first) * g.ratio
    let i = 0
    while (i + 1 < g.tops.length && g.tops[i + 1] <= q) i++
    let value = g.starts[i]
    if (i + 1 < g.tops.length && q > g.tops[i]) {
      value += (g.starts[i + 1] - g.starts[i]) * ((q - g.tops[i]) / (g.tops[i + 1] - g.tops[i]))
    }
    return clamp(value - lead)
  }

  function scrollFor(g: ReturnType<typeof geometry>, windowStart: number) {
    const u = windowStart + lead
    let i = 0
    while (i + 1 < g.tops.length && g.starts[i + 1] <= u) i++
    let q = g.tops[i] ?? 0
    if (i + 1 < g.tops.length && g.starts[i + 1] > g.starts[i] && u > g.starts[i]) {
      q += (g.tops[i + 1] - g.tops[i]) * ((u - g.starts[i]) / (g.starts[i + 1] - g.starts[i]))
    }
    return Math.max(0, Math.min(g.maxScroll, g.first + (q - g.first) / g.ratio - g.pin))
  }

  function follow(snap: boolean) {
    if (!visible()) return
    target = startAt(geometry(), window.scrollY)
    if (snap || grab !== null) {
      cancelAnimationFrame(frame)
      frame = 0
      start = target
    } else if (!frame) {
      last = performance.now()
      frame = requestAnimationFrame(tick)
    }
  }

  function tick(time: number) {
    const elapsed = Math.min(64, time - last)
    last = time
    const next = start + (target - start) * (1 - Math.exp(-elapsed / 70))
    const settled = Math.abs(target - next) < 0.05
    start = settled ? target : next
    frame = settled ? 0 : requestAnimationFrame(tick)
  }

  $effect(() => {
    if (!list) return
    const onScroll = () => follow(false)
    const onResize = () => follow(true)
    window.addEventListener('scroll', onScroll, { passive: true })
    window.addEventListener('resize', onResize)
    const initial = requestAnimationFrame(onResize)
    return () => {
      window.removeEventListener('scroll', onScroll)
      window.removeEventListener('resize', onResize)
      cancelAnimationFrame(initial)
      cancelAnimationFrame(frame)
      frame = 0
    }
  })

  function positionAt(event: PointerEvent) {
    const rect = strip!.getBoundingClientRect()
    return Math.max(0, Math.min(1, (event.clientX - rect.left) / rect.width)) * total
  }

  function moveTo(windowStart: number, behavior: ScrollBehavior) {
    const g = geometry()
    const top = scrollFor(g, clamp(windowStart))
    window.scrollTo({ top, behavior })
    if (Math.abs(startAt(g, top) - clamp(windowStart)) > 1) start = clamp(windowStart)
  }

  function pointerDown(event: PointerEvent) {
    event.preventDefault()
    strip!.setPointerCapture(event.pointerId)
    const u = positionAt(event)
    const onWindow = u >= start && u <= start + windowWidth
    grab = onWindow ? u - start : windowWidth / 2
    if (!onWindow) moveTo(u - windowWidth / 2, 'smooth')
  }

  function pointerMove(event: PointerEvent) {
    if (grab !== null) moveTo(positionAt(event) - grab, 'instant')
  }
</script>

<div bind:this={root} style:--gantt-window-start={start}>
  <div bind:this={head} class="sticky top-[var(--gantt-pin-top,0px)] z-20 border-b-2 border-sand-200 bg-card px-2 pt-2 pb-2.5">
    <div class="flex justify-between pb-1.5 text-xs tabular-nums">
      <b>{layout.timeAt(start, 'start')}</b>
      <span class="text-muted-foreground">{windowMinutes} min window</span>
      <b>{layout.timeAt(Math.min(start + windowWidth, total), 'end')}</b>
    </div>
    <div
      bind:this={strip}
      class="relative cursor-pointer touch-none py-[3px] select-none"
      aria-hidden="true"
      onpointerdown={pointerDown}
      onpointermove={pointerMove}
      onpointerup={() => (grab = null)}
      onpointercancel={() => (grab = null)}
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

  <div bind:this={list} class="relative overflow-clip [container-type:inline-size]">
    {#each entries as entry ('gap' in entry ? `gap-${entry.gap.x}` : entry.lane.lane.id)}
      {#if 'gap' in entry}
        <div class="border-y border-dashed border-sand-400 bg-sand-100 p-2 text-center text-xs text-muted-foreground" aria-hidden="true">
          {entry.gap.duration} · {entry.gap.reason}
        </div>
      {:else}
        {@const { lane, tasks } = entry.lane}
        <svelte:element
          this={lane.link ? 'a' : 'div'}
          {...lane.link ?? {}}
          role={lane.link ? undefined : 'group'}
          aria-label={lane.link ? describeLane(entry.lane) : lane.name}
          aria-current={lane.link && lane.selected ? 'true' : undefined}
          data-gantt-row
          data-from={entry.from}
          class={cn(
            'block border-b border-l-4 border-sand-200 border-l-transparent pt-2.5 pb-2 text-foreground no-underline focus-visible:-outline-offset-2',
            lane.selected && 'border-l-ink bg-sand-200',
          )}
        >
          <span class="relative z-[11] flex items-baseline gap-2 px-2">
            {#if laneIcons}<DuckIcon mood={lane.mood} class="h-4 w-auto shrink-0 self-center" />{/if}
            <span class={cn('min-w-0 flex-1 text-sm leading-snug font-semibold [overflow-wrap:anywhere]', lane.selected && 'font-bold')}>
              {lane.name}
            </span>
            {#if lane.detail}<span class="shrink-0 text-xs text-muted-foreground">{lane.detail}</span>{/if}
            {#if lane.mark}<Badge variant="outline" class="shrink-0">{lane.mark}</Badge>{/if}
          </span>
          <span class="relative mt-1.5 block h-6 overflow-hidden">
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
                style="left:{shifted(placed.x)};width:{scaled(placed.width)}"
                onclick={() => onTaskSelect?.(placed.task)}
              >
                {#if placed.segments}
                  <GanttSegments
                    segments={placed.segments.map((s) => ({ kind: s.kind, left: scaled(s.x), width: scaled(s.width) }))}
                  />
                {/if}
              </svelte:element>
            {/each}
            {#if tasks.length && entry.from < start}
              <i class="arrow-left absolute top-1.5 left-0 h-3 w-[5px] bg-ink"></i>
            {/if}
            {#if tasks.length && entry.to > start + windowWidth}
              <i class="arrow-right absolute top-1.5 right-0 h-3 w-[5px] bg-ink"></i>
            {/if}
          </span>
        </svelte:element>
      {/if}
    {/each}
    {#if layout.now}
      <div class="pointer-events-none absolute inset-y-0 z-10 w-0.5 bg-ink" style:left={shifted(layout.now.x)} aria-hidden="true">
        <span class="absolute bottom-0 left-0 bg-card px-1 text-xs font-bold">now</span>
      </div>
    {/if}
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
