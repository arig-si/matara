<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface TreeNode {
    id: string
    label: string
    link?: HTMLAnchorAttributes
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
  import { cn } from '../../utils'

  let { tree }: { tree: TreeLevel } = $props()

  const stem = [
    'relative pt-2 pl-3 md:pl-6 md:first:pt-0',
    'before:absolute before:top-0 before:bottom-0 before:left-1 before:border-l before:border-input',
    'last:before:bottom-auto last:before:h-[26px]',
    'md:before:left-3 md:first:before:top-[18px] md:last:before:h-[26px] md:only:before:hidden',
    'after:absolute after:top-[26px] after:left-1 after:w-2 after:border-t after:border-input',
    'md:after:left-3 md:after:w-3 md:first:after:top-[18px] md:first:after:left-0 md:first:after:w-6',
    'md:first:[&>[data-slot=arrow]]:top-[15px]',
  ]

  const columns = (level: TreeLevel) => {
    if (!level.root) return ''
    return level.branches.length || level.loose.length
      ? 'md:grid-cols-[minmax(0,10rem)_auto]'
      : 'md:grid-cols-[minmax(0,15rem)]'
  }
</script>

{#snippet tile(node: TreeNode)}
  <svelte:element
    this={node.link ? 'a' : 'div'}
    {...node.link ?? {}}
    id={node.id}
    data-slot="tree-node"
    class={cn(
      'flex min-h-9 items-center justify-between gap-2 rounded-md border-2 border-sand-300 bg-popover px-3 py-1.5',
      node.link && 'hover:border-ink',
    )}
  >
    <span class="min-w-0 text-body leading-5 font-semibold">{node.label}</span>
    {#if node.link}<InfoIcon class="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />{/if}
  </svelte:element>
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
      class="space-y-2 rounded-lg border-2 border-sand-300 bg-secondary px-2 pt-1.5 pb-2 md:w-fit md:min-w-[min(12rem,100%)]"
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
                <span data-slot="arrow" aria-hidden="true" class="absolute top-[23px] left-[4.5px] size-1.5 rotate-45 border-t border-r border-input md:left-[16.5px]"></span>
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

{@render level(tree)}
