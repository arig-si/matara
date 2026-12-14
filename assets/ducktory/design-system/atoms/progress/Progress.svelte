<script lang="ts" module>
  export type ProgressTone = 'brand' | 'success' | 'warning' | 'destructive'
</script>

<script lang="ts">
  import { cn } from '../../utils'

  interface Props {
    value: number
    label: string
    valueText?: string
    tone?: ProgressTone
    class?: string
  }

  let { value, label, valueText, tone = 'brand', class: className }: Props = $props()

  const fill: Record<ProgressTone, string> = {
    brand: 'bg-brand',
    success: 'bg-success',
    warning: 'bg-warning',
    destructive: 'bg-destructive',
  }
  const bounded = $derived(Math.min(100, Math.max(0, value)))
</script>

<div role="progressbar" aria-label={label} aria-valuemin={0} aria-valuemax={100} aria-valuenow={bounded} aria-valuetext={valueText} class={cn('h-2 w-full min-w-44 overflow-hidden rounded-full bg-sand-200', className)}>
  <div class={cn('h-full rounded-full', fill[tone])} style:width="{bounded}%"></div>
</div>
