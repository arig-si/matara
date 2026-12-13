<script lang="ts">
  import { cn } from '../../utils'

  interface Props {
    label: string
    current: string
    next?: string
    number?: number
    total?: number
    class?: string
  }

  let { label, current, next, number, total, class: className }: Props = $props()
</script>

<p data-slot="step-line" aria-label={label} class={cn('flex flex-wrap items-baseline gap-x-4 gap-y-0.5', className)}>
  <span class="inline-flex flex-wrap items-baseline gap-x-2.5">
    <strong class="text-[1.0625rem] font-bold">{current}</strong>
    {#if next}<span class="text-caption font-semibold text-muted-foreground"><span aria-hidden="true">→</span> {next}</span>{/if}
  </span>
  {#if number}<span class="text-caption whitespace-nowrap text-muted-foreground">step {number} of {total}</span>{/if}
</p>
