<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface TreeNode {
    id: string
    label: string
    link?: HTMLAnchorAttributes
    current?: boolean
  }

  export interface TreeLevel {
    root: TreeNode | null
    branchesLabel?: string
    branches: TreeBranch[]
    loose: TreeBranch[]
  }

  export interface TreeGroup extends TreeLevel {
    id: string
    label: string
  }

  export type TreeBranch = { id: string; node: TreeNode } | { id: string; group: TreeGroup }
</script>

<script lang="ts">
  import { InfoIcon } from '@lucide/svelte'
  import { surfaceClasses } from '../../atoms/surface/roles'
  import { cn } from '../../utils'

  let { tree }: { tree: TreeLevel } = $props()

  const stem = [
    'relative pt-2 pl-3 md:pl-6 md:first:pt-0',
    '[--stem-x:var(--spacing)] md:[--stem-x:calc(var(--spacing)*3)]',
    '[--node-center:calc(var(--node-height)/2)] [--branch-center:calc(var(--spacing)*2+var(--node-center))] md:first:[--branch-center:var(--node-center)]',
    'before:absolute before:top-0 before:bottom-0 before:left-(--stem-x) before:border-l before:border-input',
    'last:before:bottom-auto last:before:h-(--branch-center)',
    'md:first:before:top-(--branch-center) md:last:before:h-(--branch-center) md:only:before:hidden',
    'after:absolute after:top-(--branch-center) after:left-(--stem-x) after:w-2 after:border-t after:border-input',
    'md:after:w-3 md:first:after:left-0 md:first:after:w-6',
  ]

  const columns = (level: TreeLevel) => {
    if (!level.root) return ''
    return level.branches.length || level.loose.length
      ? 'md:grid-cols-[minmax(0,10rem)_auto]'
      : 'md:grid-cols-[minmax(0,15rem)]'
  }

  const tileClasses = cn(surfaceClasses.node, 'flex min-h-(--node-height) items-center justify-between gap-2 px-3 py-1.5')
</script>

{#snippet tileContent(node: TreeNode)}
  <span class="min-w-0 text-body leading-5 font-semibold">{node.label}</span>
  {#if node.link}<InfoIcon class="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />{/if}
{/snippet}

{#snippet tile(node: TreeNode)}
  {#if node.link}
    <a {...node.link} id={node.id} class={cn(tileClasses, 'hover:border-primary', node.current && 'border-primary ring-1 ring-primary')} aria-current={node.current ? 'true' : undefined} data-slot="tree-node">
      {@render tileContent(node)}
    </a>
  {:else}
    <div id={node.id} class={tileClasses} data-slot="tree-node">
      {@render tileContent(node)}
    </div>
  {/if}
{/snippet}

{#snippet branch(entry: TreeBranch)}
  {#if 'node' in entry}
    <div class="md:grid md:grid-cols-[minmax(0,15rem)]">{@render tile(entry.node)}</div>
  {:else}
    <div
      id={entry.group.id}
      role="group"
      aria-labelledby="{entry.group.id}-label"
      data-slot="tree-group"
      class={cn(surfaceClasses['node-group'], 'space-y-2 px-2 pt-1.5 pb-2 md:w-fit md:min-w-[min(12rem,100%)]')}
    >
      <p id="{entry.group.id}-label" class="text-caption leading-5">{entry.group.label}</p>
      {@render level(entry.group)}
    </div>
  {/if}
{/snippet}

{#snippet level(current: TreeLevel)}
  <div class={cn('md:grid md:items-start', columns(current))}>
    {#if current.root}{@render tile(current.root)}{/if}
    {#if current.branches.length || current.loose.length}
      <div class="min-w-0">
        {#if current.branches.length}
          <ul aria-label={current.branchesLabel}>
            {#each current.branches as entry (entry.id)}
              <li class={cn(stem)}>
                <span data-slot="arrow" aria-hidden="true" class="absolute top-[calc(var(--branch-center)-var(--spacing)*0.75)] left-[calc(var(--stem-x)+0.5px)] size-1.5 rotate-45 border-t border-r border-input"></span>
                {@render branch(entry)}
              </li>
            {/each}
          </ul>
        {/if}
        {#if current.loose.length}
          <ul class={cn('space-y-2', current.root && 'pt-2 pl-3 md:pl-6')}>
            {#each current.loose as entry (entry.id)}
              <li>{@render branch(entry)}</li>
            {/each}
          </ul>
        {/if}
      </div>
    {/if}
  </div>
{/snippet}

<div class="[--node-height:calc(var(--spacing)*9)]">
  {@render level(tree)}
</div>
