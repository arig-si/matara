<script lang="ts">
  import { onMount, type ComponentProps, type Snippet } from 'svelte'
  import { Tooltip as Base, TooltipContent, TooltipTrigger } from '@ui-sdk/svelte/tooltip'
  import { type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & {
    /** The hint. Plain text only: a tooltip can't hold focusable content. */
    content: string
    side?: 'top' | 'right' | 'bottom' | 'left'
    /** The trigger. Receives the trigger's props: spread them onto your element. */
    children: Snippet<[{ props: Record<string, unknown> }]>
  }

  let { content, side = 'top', children, delay = 300, ...rest }: Props = $props()

  let mounted = $state(false)

  onMount(() => {
    mounted = true
  })
</script>

<Base {delay} {...rest}>
  <TooltipTrigger>
    {#snippet render({ props })}
      {@render children({ props })}
    {/snippet}
  </TooltipTrigger>
  {#if mounted}
    <TooltipContent
      {side}
      sideOffset={8}
      class="z-50 max-w-64 rounded-md bg-ink px-2.5 py-1.5 text-caption font-medium text-paper shadow-md transition-[opacity,scale] duration-100 data-starting-style:scale-95 data-starting-style:opacity-0 data-ending-style:opacity-0 motion-reduce:transition-none"
    >
      {content}
    </TooltipContent>
  {/if}
</Base>
