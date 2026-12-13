<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import DuckIcon from '../../atoms/duck-icon/DuckIcon.svelte'
  import Tooltip from '../../atoms/tooltip/Tooltip.svelte'
  import { cn } from '../../utils'
  import {
    formatClock,
    formatDate,
    layoutGantt,
    type GanttLane,
    type GanttStatus,
    type GanttTask,
    type PlacedTask,
  } from './layout'

  interface Props extends Omit<HTMLAttributes<HTMLElement>, 'title'> {
    lanes: GanttLane[]
    tasks: GanttTask[]
    /** Accessible name for the chart. */
    label?: string
    /** Draws the now line, YYYY-MM-DDTHH:mm. */
    now?: string
    /** Highlights one task and its links. */
    selectedId?: string | null
    /** Length of one grid slot. Divides an hour: 5, 10, 15, 20, 30 or 60. */
    slotMinutes?: number
    /** Width of one slot in px. */
    slotWidth?: number
    onTaskSelect?: (task: GanttTask) => void
  }

  let {
    lanes,
    tasks,
    label = 'Schedule',
    now,
    selectedId = null,
    slotMinutes = 15,
    slotWidth = 28,
    onTaskSelect,
    class: className,
    ...rest
  }: Props = $props()

  const metrics = $derived({ slotMinutes, slotWidth, rowHeight: 44, barHeight: 30 })
  const layout = $derived(layoutGantt(lanes, tasks, metrics, now))
  const byId = $derived(new Map(tasks.map((t) => [t.id, t])))

  let hoveredId = $state<string | null>(null)
  let scroller = $state<HTMLDivElement>()
  let scrolledToNow = false

  // Open with now in view, an hour in from the left edge.
  $effect(() => {
    if (!scroller || scrolledToNow || !layout.now) return
    scroller.scrollLeft = Math.max(0, layout.now.x - layout.hourWidth)
    scrolledToNow = true
  })

  const focusId = $derived(hoveredId ?? selectedId)
  const related = $derived.by(() => {
    if (!focusId) return null
    const ids = new Set([focusId])
    for (const l of layout.links) {
      if (l.from === focusId) ids.add(l.to)
      if (l.to === focusId) ids.add(l.from)
    }
    return ids
  })
  const conflicted = $derived(new Set(layout.links.filter((l) => l.conflict).map((l) => l.to)))

  /** Quarter lines faint, hour lines stronger: one background, no element per slot. */
  const grid = $derived(
    [
      `repeating-linear-gradient(to right, var(--dt-neutral-300) 0 1px, transparent 1px ${layout.hourWidth}px)`,
      `repeating-linear-gradient(to right, var(--dt-neutral-200) 0 1px, transparent 1px ${slotWidth}px)`,
    ].join(', '),
  )

  const statusLabel: Record<GanttStatus, string> = { todo: 'To do', doing: 'In progress', done: 'Done' }
  const statusClass: Record<GanttStatus, string> = {
    todo: 'border-2 border-ink bg-popover text-ink',
    doing: 'bg-brand text-brand-foreground',
    done: 'bg-ink text-paper',
  }

  const when = (p: PlacedTask) => `${formatClock(p.start)}–${formatClock(p.end)}`

  function describe(p: PlacedTask, laneName: string) {
    const deps = (p.task.dependsOn ?? []).map((id) => byId.get(id)?.name).filter(Boolean)
    const parts = [
      p.task.name,
      laneName,
      `${formatDate(p.start)}, ${formatClock(p.start)} to ${formatClock(p.end)}`,
      statusLabel[p.task.status ?? 'todo'],
    ]
    if (deps.length) parts.push(`after ${deps.join(' and ')}`)
    if (conflicted.has(p.task.id)) parts.push('starts before a dependency ends')
    return parts.join(', ')
  }

  const tip = (p: PlacedTask) =>
    `${p.task.name} · ${when(p)}${conflicted.has(p.task.id) ? ' · starts before a dependency ends' : ''}`
</script>

<figure
  aria-label={label}
  class={cn('m-0 flex max-w-full min-w-0 overflow-hidden rounded-xl border-2 border-sand-200 bg-background', className)}
  {...rest}
>
  <!-- Lane labels: fixed, outside the horizontal scroll -->
  <div class="w-28 shrink-0 border-r-2 border-sand-200 bg-card sm:w-44" aria-hidden="true">
    <div class="h-14 border-b-2 border-sand-200"></div>
    {#each layout.lanes as { lane, height }, i (lane.id)}
      <div
        class={cn('flex items-center gap-2 px-2.5 sm:px-3', i > 0 && 'border-t border-sand-200')}
        style:height="{height}px"
      >
        <DuckIcon mood={lane.mood} class="h-5 w-auto shrink-0" />
        <span class="truncate text-[0.8125rem] font-semibold sm:text-sm">{lane.name}</span>
      </div>
    {/each}
  </div>

  <div bind:this={scroller} class="min-w-0 flex-1 overflow-x-auto" tabindex="-1">
    <div class="relative" style:width="{layout.width}px">
      <!-- Header: days, then hours with quarter ticks -->
      <div class="relative h-14 border-b-2 border-sand-200">
        {#each layout.days as day (day.label)}
          <div class="absolute top-0 h-7 border-l border-sand-300 first:border-l-0" style:left="{day.x}px" style:width="{day.width}px">
            <span class="sticky left-0 inline-block px-2 pt-1.5 text-xs font-semibold whitespace-nowrap text-muted-foreground">
              {day.label}
            </span>
          </div>
        {/each}
        <div class="absolute inset-x-0 bottom-0 h-2" style:background-image={grid}></div>
        {#each layout.hours as hour (hour.x)}
          <div
            class={cn(
              'absolute top-7 h-5 border-l border-sand-300 pl-1.5 text-[0.6875rem] leading-5 font-semibold text-foreground tabular-nums',
              layout.now && hour.x > layout.now.x - 44 && hour.x < layout.now.x + 84 && 'text-transparent',
            )}
            style:left="{hour.x}px"
            style:width="{hour.width}px"
          >
            {hour.label}
          </div>
        {/each}
        {#if layout.now}
          <div
            class="now-flag absolute top-7 flex h-5 items-center bg-duck pr-1.5 pl-3 text-[0.6875rem] leading-none font-bold whitespace-nowrap text-ink tabular-nums"
            style:left="{layout.now.x - 1}px"
          >
            Now {layout.now.label}
          </div>
        {/if}
      </div>

      <!-- Body -->
      <div class="relative" style:height="{layout.height}px" style:background-image={grid}>
        {#each layout.lanes as { lane, y }, i (lane.id)}
          {#if i > 0}<div class="absolute inset-x-0 h-px bg-sand-200" style:top="{y}px"></div>{/if}
        {/each}

        {#if layout.now}
          <div class="pointer-events-none absolute inset-y-0 w-0.5 -translate-x-1/2 bg-ink" style:left="{layout.now.x}px"></div>
        {/if}

        <svg class="pointer-events-none absolute inset-0 overflow-visible" width={layout.width} height={layout.height} aria-hidden="true">
          <defs>
            {#each [['quiet', 'var(--dt-neutral-500)'], ['strong', 'var(--dt-ink)'], ['conflict', 'var(--dt-red-600)']] as [id, color] (id)}
              <marker id="gantt-arrow-{id}" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="8" markerHeight="8" orient="auto">
                <path d="M1 1 L7 4 L1 7" fill="none" stroke={color} stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" />
              </marker>
            {/each}
          </defs>
          {#each layout.links as link (link.from + '>' + link.to)}
            {@const lit = (link.from === focusId || link.to === focusId) && !!related}
            {@const kind = link.conflict ? 'conflict' : lit ? 'strong' : 'quiet'}
            <path
              d={link.d}
              fill="none"
              stroke={kind === 'conflict' ? 'var(--dt-red-600)' : kind === 'strong' ? 'var(--dt-ink)' : 'var(--dt-neutral-500)'}
              stroke-width={lit ? 2.5 : 1.75}
              stroke-dasharray={link.conflict ? '4 3' : undefined}
              marker-end="url(#gantt-arrow-{kind})"
              class="transition-opacity duration-150"
              opacity={related && !lit ? 0.25 : 1}
            />
          {/each}
        </svg>

        {#each layout.tasks as placed (placed.task.id)}
          {@const task = placed.task}
          {@const laneName = lanes.find((l) => l.id === task.laneId)?.name ?? ''}
          <Tooltip content={tip(placed)}>
            {#snippet children({ props })}
              <button
                {...props}
                type="button"
                aria-label={describe(placed, laneName)}
                aria-pressed={selectedId === task.id}
                class={cn(
                  'absolute z-10 flex cursor-pointer items-center overflow-hidden rounded-md px-2.5 text-left text-[0.8125rem] font-semibold whitespace-nowrap',
                  'transition-[opacity,box-shadow] duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring',
                  statusClass[task.status ?? 'todo'],
                  conflicted.has(task.id) && 'ring-2 ring-destructive ring-offset-2 ring-offset-background',
                  selectedId === task.id && 'shadow-md ring-2 ring-ink ring-offset-2 ring-offset-background',
                  related && !related.has(task.id) && 'opacity-40',
                )}
                style:left="{placed.x}px"
                style:top="{placed.y}px"
                style:width="{placed.width}px"
                style:height="{metrics.barHeight}px"
                onmouseenter={() => (hoveredId = task.id)}
                onmouseleave={() => (hoveredId = null)}
                onfocusin={() => (hoveredId = task.id)}
                onfocusout={() => (hoveredId = null)}
                onclick={() => onTaskSelect?.(task)}
              >
                {#if placed.label !== 'none'}<span class="truncate">{task.name}</span>{/if}
              </button>
            {/snippet}
          </Tooltip>
        {/each}
      </div>
    </div>
  </div>
</figure>

<style>
  /* The brand cut: the flag's left edge is the 54° diagonal, 1.25rem tall. */
  .now-flag {
    clip-path: polygon(calc(1.25rem * 0.7265) 0, 100% 0, 100% 100%, 0 100%);
  }
</style>
