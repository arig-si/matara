<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../design-system'

  interface Props extends HTMLAttributes<HTMLElement> {
    label?: string
  }

  let { label, class: className, children, ...rest }: Props = $props()
</script>

<section class={cn('flex flex-col rounded-xl bg-paper p-6', className)} {...rest}>
  {#if label}
    <h2 class="mb-2 text-xs font-semibold tracking-[0.14em] text-sand-600 uppercase">{label}</h2>
  {/if}
  {@render children?.()}
</section>
