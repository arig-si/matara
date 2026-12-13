<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import Badge from '../../atoms/badge/Badge.svelte'
  import DuckIcon from '../../atoms/duck-icon/DuckIcon.svelte'
  import Tooltip from '../../atoms/tooltip/Tooltip.svelte'
  import { cn } from '../../utils'
  import GanttNarrow from './GanttNarrow.svelte'
  import GanttSegments from './GanttSegments.svelte'
  import {
    formatClock,
    formatDate,
    layoutGantt,
    segmentLabel,
    summarizeSegments,
    type GanttGap,
    type GanttLane,
    type GanttSegmentKind,
    type GanttStatus,
    type GanttTask,
    type PlacedLane,
    type PlacedTask,
  } from './layout'

  interface Props extends Omit<HTMLAttributes<HTMLElement>, 'title'> {
    lanes: GanttLane[]
    tasks: GanttTask[]
    gaps?: GanttGap[]
    label?: string
    now?: string
    selectedId?: string | null
    slotMinutes?: number
    slotWidth?: number
    laneIcons?: boolean
    cornerLabel?: string
    narrowLayout?: 'scroll' | 'window'
    windowMinutes?: number
    segmentLabels?: Partial<Record<GanttSegmentKind, string>>
    onTaskSelect?: (task: GanttTask) => void
  }

  const uid = $props.id()

  let {
    lanes,
    tasks,
    gaps = [],
    label = 'Schedule',
    now,
    selectedId = null,
    slotMinutes = 15,
    slotWidth = 28,
    laneIcons = true,
    cornerLabel,
    narrowLayout = 'scroll',
    windowMinutes = 15,
    segmentLabels,
    onTaskSelect,
    class: className,
    ...rest
  }: Props = $props()

  const labels = $derived({ ...segmentLabel, ...segmentLabels })
  const metrics = $derived({ slotMinutes, slotWidth, rowHeight: 44, barHeight: 30, gapWidth: 72 })
  const layout = $derived(layoutGantt(lanes, tasks, metrics, now, gaps))
  const byId = $derived(new Map(tasks.map((t) => [t.id, t])))
  const detailed = $derived(lanes.some((l) => l.detail !== undefined || l.mark !== undefined))

  let hoveredId = $state<string | null>(null)
  let hoveredLaneId = $state<string | null>(null)
  let scroller = $state<HTMLDivElement>()
  let scrolledToNow = false

  $effect(() => {
    if (!scroller || scrolledToNow || !layout.now || !scroller.clientWidth) return
    const lead = Math.min(layout.hourWidth, scroller.clientWidth * 0.75)
    scroller.scrollLeft = Math.max(0, layout.now.x - lead)
    scrolledToNow = true
  })

  const focusId = $derived(hoveredId ?? selectedId)
  const related = $derived.by(() => {
    if (!focusId || !layout.links.length) return null
    const ids = new Set([focusId])
    for (const l of layout.links) {
      if (l.from === focusId) ids.add(l.to)
      if (l.to === focusId) ids.add(l.from)
    }
    return ids
  })
  const conflicted = $derived(new Set(layout.links.filter((l) => l.conflict).map((l) => l.to)))

  const pieceGrid = $derived(
    `repeating-linear-gradient(to right, var(--dt-neutral-200) 0 1px, transparent 1px ${slotWidth}px)`,
  )
  const gridOffset = (from: number) => -((((from % slotMinutes) + slotMinutes) % slotMinutes) * layout.pxPerMinute)

  const statusLabel: Record<GanttStatus, string> = { todo: 'To do', doing: 'In progress', done: 'Done' }
  const statusClass: Record<GanttStatus, string> = {
    todo: 'border-2 border-ink bg-popover text-ink',
    doing: 'bg-brand text-brand-foreground',
    done: 'bg-ink text-paper',
  }

  const when = (p: PlacedTask) => `${formatClock(p.start)}–${formatClock(p.end)}`

  function describe(p: PlacedTask, laneName: string, named = true) {
    const deps = (p.task.dependsOn ?? []).map((id) => byId.get(id)?.name).filter(Boolean)
    const parts = [
      named ? p.task.name : '',
      laneName === p.task.name ? '' : laneName,
      `${formatDate(p.start)}, ${formatClock(p.start)} to ${
        formatDate(p.end) === formatDate(p.start) ? '' : `${formatDate(p.end)}, `
      }${formatClock(p.end)}`,
      ...(p.segments ? summarizeSegments(p.segments, labels) : [statusLabel[p.task.status ?? 'todo']]),
    ].filter(Boolean)
    if (deps.length) parts.push(`after ${deps.join(' and ')}`)
    if (conflicted.has(p.task.id)) parts.push('starts before a dependency ends')
    return parts.join(', ')
  }

  const tip = (p: PlacedTask) =>
    [
      p.task.name,
      when(p),
      ...(p.segments ? summarizeSegments(p.segments, labels) : []),
      ...(conflicted.has(p.task.id) ? ['starts before a dependency ends'] : []),
    ].join(' · ')

  const sharesLaneStop = (placed: PlacedLane) => !!placed.lane.link && !onTaskSelect && placed.tasks.length === 1

  const describeLane = (placed: PlacedLane) =>
    [
      placed.lane.name,
      placed.lane.detail,
      placed.lane.mark,
      ...(sharesLaneStop(placed) ? [describe(placed.tasks[0], '', placed.tasks[0].task.name !== placed.lane.name)] : []),
    ]
      .filter(Boolean)
      .join(', ')

  function enterLane(placed: PlacedLane) {
    hoveredLaneId = placed.lane.id
    if (placed.tasks.length === 1) hoveredId = placed.tasks[0].task.id
  }

  function leaveLane() {
    hoveredLaneId = null
    hoveredId = null
  }
</script>

<figure
  aria-label={label}
  class={cn('m-0 max-w-full min-w-0 overflow-clip rounded-xl border-2 border-sand-200 bg-background', className)}
  {...rest}
>
  {#if layout.gaps.length}
    <ul class="sr-only" aria-label="Idle time">
      {#each layout.gaps as gap (gap.x)}
        <li>{formatDate(gap.from)}, {formatClock(gap.from)} to {formatClock(gap.to)}, {gap.duration}, {gap.reason}</li>
      {/each}
    </ul>
  {/if}

  <div class={cn('flex min-w-0', narrowLayout === 'window' && 'max-sm:hidden')}>
    <div class={cn('shrink-0 border-r-2 border-sand-200 bg-card', detailed ? 'w-40 sm:w-64 lg:w-80' : 'w-28 sm:w-44')}>
      <div class="flex h-14 items-end border-b-2 border-sand-200 px-3 pb-1 text-xs font-semibold text-muted-foreground">
        {cornerLabel}
      </div>
      {#each layout.lanes as placedLane, i (placedLane.lane.id)}
        {@const lane = placedLane.lane}
        <svelte:element
          this={lane.link ? 'a' : 'div'}
          {...lane.link ?? {}}
          role={lane.link ? undefined : 'presentation'}
          aria-hidden={lane.link ? undefined : 'true'}
          aria-label={lane.link ? describeLane(placedLane) : undefined}
          aria-current={lane.link && lane.selected ? 'true' : undefined}
          title={detailed ? [lane.name, lane.detail].filter(Boolean).join(' · ') : undefined}
          class={cn(
            'flex items-center gap-2 border-l-4 border-l-transparent px-1.5 text-foreground no-underline sm:px-2',
            'focus-visible:-outline-offset-2',
            i > 0 && 'border-t border-t-sand-200',
            hoveredLaneId === lane.id && lane.link && 'bg-sand-200/60',
            lane.selected && 'border-l-ink bg-sand-200',
          )}
          style="height:{placedLane.height}px"
          onmouseenter={() => enterLane(placedLane)}
          onmouseleave={leaveLane}
          onfocusin={() => enterLane(placedLane)}
          onfocusout={leaveLane}
        >
          {#if laneIcons}<DuckIcon mood={lane.mood} class="h-5 w-auto shrink-0" />{/if}
          <span class="flex min-w-0 flex-1 flex-col leading-tight">
            <span class={cn('truncate text-caption font-semibold sm:text-sm', lane.selected && 'font-bold')}>
              {lane.name}
            </span>
            {#if lane.detail}<span class="truncate text-xs text-muted-foreground">{lane.detail}</span>{/if}
          </span>
          {#if lane.mark}<Badge variant="outline" class="shrink-0">{lane.mark}</Badge>{/if}
        </svelte:element>
      {/each}
    </div>

    <div bind:this={scroller} class="min-w-0 flex-1 overflow-x-auto focus-visible:-outline-offset-2" tabindex="0" role="region" aria-label="{label}, scrolls sideways">
      <div class="relative" style:width="{layout.width}px">
        <div class="relative h-14 border-b-2 border-sand-200">
          {#each layout.days as day (day.x)}
            <div class="absolute top-0 h-7 overflow-clip border-l border-sand-300 first:border-l-0" style:left="{day.x}px" style:width="{day.width}px">
              <span class="sticky left-0 inline-block px-2 pt-1.5 text-xs font-semibold whitespace-nowrap text-muted-foreground">
                {day.label}
              </span>
            </div>
          {/each}
          {#each layout.linear as piece (piece.x)}
            <div
              class="absolute bottom-0 h-2"
              style:left="{piece.x}px"
              style:width="{piece.width}px"
              style:background-image={pieceGrid}
              style:background-position-x="{gridOffset(piece.from)}px"
            ></div>
          {/each}
          {#each layout.ticks as tick (tick.x)}
            <div
              class={cn(
                'absolute top-7 h-5 border-l border-sand-300 pl-1.5 text-[0.6875rem] leading-5 font-semibold whitespace-nowrap text-foreground tabular-nums',
                layout.now && tick.x > layout.now.x - 44 && tick.x < layout.now.x + 84 && 'text-transparent',
              )}
              style:left="{tick.x}px"
            >
              {tick.label}
            </div>
          {/each}
          {#each layout.gaps as gap (gap.x)}
            <div
              class="absolute top-7 flex h-7 items-center justify-center overflow-hidden border-x-2 border-dashed border-sand-400 bg-sand-100 text-[0.6875rem] font-bold whitespace-nowrap text-muted-foreground tabular-nums"
              style:left="{gap.x}px"
              style:width="{gap.width}px"
              aria-hidden="true"
            >
              {gap.duration}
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

        <div class="relative" style:height="{layout.height}px">
          {#each layout.lanes as placedLane, i (placedLane.lane.id)}
            {@const lane = placedLane.lane}
            <svelte:element
              this={lane.link ? 'a' : 'div'}
              {...lane.link ?? {}}
              role="presentation"
              tabindex={lane.link ? -1 : undefined}
              aria-hidden="true"
              class={cn(
                'absolute inset-x-0',
                i > 0 && 'border-t border-sand-200',
                hoveredLaneId === lane.id && lane.link && 'bg-sand-100',
                lane.selected && 'bg-sand-200/60',
              )}
              style="top:{placedLane.y}px;height:{placedLane.height}px"
              onmouseenter={() => enterLane(placedLane)}
              onmouseleave={leaveLane}
            ></svelte:element>
          {/each}

          {#each layout.linear as piece (piece.x)}
            <div
              class="pointer-events-none absolute inset-y-0"
              style:left="{piece.x}px"
              style:width="{piece.width}px"
              style:background-image={pieceGrid}
              style:background-position-x="{gridOffset(piece.from)}px"
            ></div>
          {/each}
          {#each layout.lines as line (line)}
            <div class="pointer-events-none absolute inset-y-0 w-px bg-sand-300" style:left="{line}px"></div>
          {/each}

          {#each layout.gaps as gap (gap.x)}
            <div
              class="pointer-events-none absolute inset-y-0 z-[11] flex items-center justify-center overflow-hidden border-x-2 border-dashed border-sand-400 bg-sand-100 py-1"
              style:left="{gap.x}px"
              style:width="{gap.width}px"
              aria-hidden="true"
            >
              <span class="max-h-full overflow-hidden text-center text-[0.6875rem] leading-tight font-semibold text-muted-foreground [writing-mode:vertical-rl]">
                {gap.reason}
              </span>
            </div>
          {/each}

          {#if layout.now}
            <div class="pointer-events-none absolute inset-y-0 z-[12] w-0.5 -translate-x-1/2 bg-ink" style:left="{layout.now.x}px"></div>
          {/if}

          <svg
            class={cn('pointer-events-none absolute inset-0 overflow-visible', layout.gaps.length && 'z-[11]')}
            width={layout.width}
            height={layout.height}
            aria-hidden="true"
          >
            <defs>
              {#each [['quiet', 'var(--dt-neutral-500)'], ['strong', 'var(--dt-ink)'], ['conflict', 'var(--dt-red-600)']] as [id, color] (id)}
                <marker id="{uid}-arrow-{id}" viewBox="0 0 8 8" refX="7" refY="4" markerWidth="8" markerHeight="8" orient="auto">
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
                marker-end="url(#{uid}-arrow-{kind})"
                class="transition-opacity duration-150"
                opacity={related && !lit ? 0.25 : 1}
              />
            {/each}
          </svg>

          {#each layout.lanes as placedLane (placedLane.lane.id)}
            {@const lane = placedLane.lane}
            {#each placedLane.tasks as placed (placed.task.id)}
              {@const task = placed.task}
              {@const linked = !!lane.link && !onTaskSelect}
              {@const shared = sharesLaneStop(placedLane)}
              <Tooltip content={tip(placed)}>
                {#snippet children({ props })}
                  <svelte:element
                    this={linked ? 'a' : 'button'}
                    {...props}
                    {...linked ? lane.link : { type: 'button' }}
                    role={linked ? 'link' : 'button'}
                    tabindex={shared ? -1 : 0}
                    aria-hidden={shared ? 'true' : undefined}
                    aria-label={describe(placed, lane.name)}
                    aria-pressed={linked ? undefined : selectedId === task.id}
                    aria-current={linked && lane.selected ? 'true' : undefined}
                    class={cn(
                      'absolute z-10 flex cursor-pointer items-center overflow-hidden rounded-md text-left text-caption font-semibold whitespace-nowrap no-underline',
                      'transition-[opacity,box-shadow] duration-150 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring',
                      placed.segments
                        ? 'border border-sand-500 bg-sand-200 p-0'
                        : cn(placed.width >= 24 && 'px-2.5', statusClass[task.status ?? 'todo']),
                      conflicted.has(task.id) && 'ring-2 ring-destructive ring-offset-2 ring-offset-background',
                      selectedId === task.id && 'shadow-md ring-2 ring-ink ring-offset-2 ring-offset-background',
                      related && !related.has(task.id) && 'opacity-40',
                    )}
                    style="left:{placed.x}px;top:{placed.y}px;width:{placed.width}px;height:{metrics.barHeight}px"
                    onmouseenter={() => {
                      hoveredId = task.id
                      hoveredLaneId = lane.id
                    }}
                    onmouseleave={leaveLane}
                    onfocusin={() => (hoveredId = task.id)}
                    onfocusout={() => (hoveredId = null)}
                    onclick={() => onTaskSelect?.(task)}
                  >
                    {#if placed.segments}
                      <GanttSegments
                        segments={placed.segments.map((s) => ({ kind: s.kind, left: `${s.x - 1}px`, width: `${s.width}px` }))}
                      />
                    {:else if placed.label !== 'none'}
                      <span class="truncate" style:max-width="{placed.labelRoom - 20}px">{task.name}</span>
                    {/if}
                  </svelte:element>
                {/snippet}
              </Tooltip>
            {/each}
          {/each}
        </div>
      </div>
    </div>
  </div>

  {#if narrowLayout === 'window'}
    <div class="sm:hidden">
      <GanttNarrow
        {layout}
        {selectedId}
        {laneIcons}
        {windowMinutes}
        {describe}
        {describeLane}
        {onTaskSelect}
      />
    </div>
  {/if}
</figure>

<style>
  .now-flag {
    clip-path: polygon(calc(1.25rem * 0.7265) 0, 100% 0, 100% 100%, 0 100%);
  }
</style>
