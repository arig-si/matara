<script lang="ts">
  import type { ComponentProps, Snippet } from 'svelte'
  import { Checkbox as Base, CheckboxIndicator } from '@ui-sdk/svelte/checkbox'
  import { CheckIcon, MinusIcon } from '@lucide/svelte'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & {
    /** Label text. The box and the text become one pressable label. */
    children?: Snippet
  }

  let { checked = $bindable(), class: className, children, ...rest }: Props = $props()
</script>

{#snippet box()}
  <Base
    bind:checked
    class={cn(
      'grid size-5 shrink-0 cursor-pointer place-items-center rounded-[6px] border-2 border-ink bg-popover text-ink transition-colors',
      'data-checked:bg-brand data-indeterminate:bg-brand',
      'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring',
      'data-disabled:cursor-not-allowed data-disabled:opacity-50 data-invalid:border-destructive',
      className as string,
    )}
    {...rest}
  >
    <CheckboxIndicator aria-hidden="true" class="grid place-items-center">
      {#snippet children(state)}
        {#if state.indeterminate}<MinusIcon class="size-3.5" strokeWidth={4} />{:else}<CheckIcon class="size-3.5" strokeWidth={4} />{/if}
      {/snippet}
    </CheckboxIndicator>
  </Base>
{/snippet}

{#if children}
  <label class="inline-flex cursor-pointer items-center gap-2.5 text-[0.9375rem] has-data-disabled:cursor-not-allowed has-data-disabled:opacity-60">
    {@render box()}
    <span>{@render children()}</span>
  </label>
{:else}
  {@render box()}
{/if}
