<script lang="ts">
  import type { ComponentProps, Snippet } from 'svelte'
  import { Radio as Base, RadioIndicator } from '@ui-sdk/svelte/radio'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & {
    /** Label text. */
    children?: Snippet
  }

  let { class: className, children, ...rest }: Props = $props()
</script>

<label class="inline-flex cursor-pointer items-center gap-2.5 text-[0.9375rem] has-data-disabled:cursor-not-allowed has-data-disabled:opacity-60">
  <Base
    class={cn(
      'grid size-5 shrink-0 cursor-pointer place-items-center rounded-full border-2 border-ink bg-popover transition-colors',
      'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring',
      className as string,
    )}
    {...rest}
  >
    <RadioIndicator class="size-2.5 rounded-full bg-ink" />
  </Base>
  {#if children}<span>{@render children()}</span>{/if}
</label>
