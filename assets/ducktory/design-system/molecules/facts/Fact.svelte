<script lang="ts">
  import type { Snippet } from 'svelte'
  import { cn } from '../../utils'

  interface Props {
    label: string
    value: string | Snippet
    note?: string
    flagged?: boolean
    class?: string
    children?: Snippet
  }

  let { label, value, note, flagged = false, class: className, children }: Props = $props()
</script>

<div data-slot="fact" class={cn('flex min-w-28 flex-col gap-0.5', className)}>
  <dt class="text-xs font-semibold tracking-wide text-muted-foreground uppercase">{label}</dt>
  <dd class="font-display text-xl font-bold tabular-nums wrap-anywhere">
    {#if typeof value === 'string'}{value}{:else}{@render value()}{/if}
  </dd>
  {#if note}<dd class={cn('text-[0.8125rem]', flagged ? 'font-semibold text-warning-strong' : 'text-muted-foreground')}>{note}</dd>{/if}
  {#if children}<dd>{@render children()}</dd>{/if}
</div>
