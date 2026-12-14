<script lang="ts">
  import type { Snippet } from 'svelte'
  import BlockStack from '../../atoms/block-stack/BlockStack.svelte'
  import Button from '../../atoms/button/Button.svelte'
  import { cn } from '../../utils'

  interface Props {
    moreLabel?: string
    lessLabel?: string
    children?: Snippet
  }

  let { moreLabel = 'Show more', lessLabel = 'Show less', children }: Props = $props()

  const collapsedHeight = 224
  const smallestCutWorthFolding = 24
  const id = $props.id()
  let body = $state<HTMLDivElement>()
  let tall = $state(false)
  let open = $state(false)

  $effect(() => {
    if (!body) return
    const node = body
    const measure = () => (tall = node.scrollHeight > collapsedHeight + smallestCutWorthFolding)
    const observer = new ResizeObserver(measure)
    observer.observe(node)
    for (const child of node.children) observer.observe(child)
    measure()
    return () => observer.disconnect()
  })
</script>

<BlockStack gap="small" align="start">
  <div
    {id}
    bind:this={body}
    class={cn('w-full', tall && !open && 'overflow-hidden [mask-image:linear-gradient(to_bottom,black_70%,transparent)]')}
    style:max-height={tall && !open ? `${collapsedHeight}px` : undefined}
  >
    {@render children?.()}
  </div>
  {#if tall}
    <Button variant="link" aria-expanded={open} aria-controls={id} onclick={() => (open = !open)}>
      {open ? lessLabel : moreLabel}
    </Button>
  {/if}
</BlockStack>
