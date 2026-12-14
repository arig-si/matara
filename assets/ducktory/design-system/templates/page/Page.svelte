<script lang="ts">
  import type { Snippet } from 'svelte'
  import InlineStack from '../../atoms/inline-stack/InlineStack.svelte'
  import { cn } from '../../utils'

  interface Props {
    width?: 'narrow' | 'default' | 'wide'
    class?: string
    header?: Snippet
    children?: Snippet
    actions?: Snippet
  }

  let { width = 'default', class: className, header, children, actions }: Props = $props()

  const widths = { narrow: 'max-w-2xl', default: 'max-w-4xl', wide: 'max-w-6xl' }
</script>

<div class={cn('mx-auto flex w-full min-w-0 flex-col gap-loose px-4 py-8 sm:px-8', widths[width], className)}>
  {@render header?.()}
  {@render children?.()}
  {#if actions}<InlineStack>{@render actions()}</InlineStack>{/if}
</div>
