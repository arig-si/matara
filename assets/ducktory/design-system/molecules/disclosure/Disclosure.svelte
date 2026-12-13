<script lang="ts">
  import type { Snippet } from 'svelte'
  import { Collapsible, CollapsiblePanel, CollapsibleTrigger } from '@ui-sdk/svelte/collapsible'
  import { ChevronRightIcon } from '@lucide/svelte'
  import { cn } from '../../utils'

  interface Props {
    summary: string
    open?: boolean
    class?: string
    children?: Snippet
  }

  let { summary, open = $bindable(false), class: className, children }: Props = $props()
</script>

<Collapsible bind:open class={cn('flex flex-col gap-2', className)}>
  <CollapsibleTrigger class="group flex cursor-pointer items-center gap-1.5 self-start rounded-sm text-sm font-semibold focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring">
    <ChevronRightIcon class="size-4 transition-transform group-data-open:rotate-90 motion-reduce:transition-none" aria-hidden="true" />
    {summary}
  </CollapsibleTrigger>
  <CollapsiblePanel>{@render children?.()}</CollapsiblePanel>
</Collapsible>
