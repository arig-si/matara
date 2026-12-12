<script lang="ts">
  import type { ComponentProps, Snippet } from 'svelte'
  import { Switch as Base, SwitchThumb } from '@ui-sdk/svelte/switch'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children'> & {
    /** Label text, placed before the switch. */
    children?: Snippet
  }

  let { checked = $bindable(), class: className, children, ...rest }: Props = $props()
</script>

{#snippet control()}
  <Base
    bind:checked
    class={cn(
      'inline-flex h-7 w-12 shrink-0 cursor-pointer items-center rounded-full border-2 border-ink bg-sand-200 p-0.5 transition-colors',
      'data-checked:bg-brand',
      'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring',
      'data-disabled:cursor-not-allowed data-disabled:opacity-50',
      className as string,
    )}
    {...rest}
  >
    <SwitchThumb
      class="block size-5 rounded-full bg-ink transition-transform duration-200 ease-out data-checked:translate-x-5 motion-reduce:transition-none"
    />
  </Base>
{/snippet}

{#if children}
  <label class="inline-flex cursor-pointer items-center justify-between gap-3 text-[0.9375rem] has-data-disabled:cursor-not-allowed has-data-disabled:opacity-60">
    <span>{@render children()}</span>
    {@render control()}
  </label>
{:else}
  {@render control()}
{/if}
