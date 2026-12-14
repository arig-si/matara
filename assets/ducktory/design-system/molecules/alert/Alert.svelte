<script lang="ts" module>
  export type AlertTone = 'info' | 'success' | 'warning' | 'destructive'
</script>

<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { CircleAlertIcon, CircleCheckIcon, InfoIcon, TriangleAlertIcon } from '@lucide/svelte'
  import { cn } from '../../utils'

  interface Props extends Omit<HTMLAttributes<HTMLDivElement>, 'title'> {
    tone?: AlertTone
    title?: string
    pinned?: boolean
  }

  let { tone = 'info', title, pinned = false, class: className, children, ...rest }: Props = $props()

  const tones: Record<AlertTone, string> = {
    info: 'border-sand-300 bg-muted',
    success: 'border-success bg-success-soft',
    warning: 'border-warning bg-warning-soft',
    destructive: 'border-destructive bg-destructive-soft',
  }
  const icons = { info: InfoIcon, success: CircleCheckIcon, warning: TriangleAlertIcon, destructive: CircleAlertIcon }
  const Icon = $derived(icons[tone])
</script>

<div data-slot="alert" role={tone === 'destructive' ? 'alert' : 'status'} class={cn('flex gap-3 rounded-lg border-2 p-4 text-body text-foreground', tones[tone], pinned && 'fixed bottom-4 left-4 z-50 max-w-sm', className)} {...rest}>
  <Icon class="mt-0.5 size-5 shrink-0" aria-hidden="true" />
  <div class="min-w-0 flex-1">
    {#if title}<p class="font-semibold">{title}</p>{/if}
    {@render children?.()}
  </div>
</div>
