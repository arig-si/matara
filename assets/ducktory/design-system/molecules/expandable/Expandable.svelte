<script lang="ts">
  import type { Snippet } from 'svelte'
  import { cn } from '../../utils'

  interface Props {
    moreLabel?: string
    lessLabel?: string
    collapsedHeight?: number
    class?: string
    children?: Snippet
  }

  let { moreLabel = 'Show more', lessLabel = 'Show less', collapsedHeight = 224, class: className, children }: Props = $props()

  const id = $props.id()
  let body = $state<HTMLDivElement>()
  let tall = $state(false)
  let open = $state(false)

  $effect(() => {
    if (!body) return
    const node = body
    const measure = () => (tall = node.scrollHeight > collapsedHeight + 24)
    const observer = new ResizeObserver(measure)
    observer.observe(node)
    for (const child of node.children) observer.observe(child)
    measure()
    return () => observer.disconnect()
  })
</script>

<div class={cn('flex min-w-0 flex-col items-start gap-2', className)}>
  <div
    {id}
    bind:this={body}
    class={cn('w-full', tall && !open && 'overflow-hidden [mask-image:linear-gradient(to_bottom,black_70%,transparent)]')}
    style:max-height={tall && !open ? `${collapsedHeight}px` : undefined}
  >
    {@render children?.()}
  </div>
  {#if tall}
    <button
      type="button"
      aria-expanded={open}
      aria-controls={id}
      class="cursor-pointer rounded-sm text-sm font-semibold underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring"
      onclick={() => (open = !open)}
    >
      {open ? lessLabel : moreLabel}
    </button>
  {/if}
</div>
