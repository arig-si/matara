<script lang="ts" module>
  export type BadgeVariant = 'neutral' | 'ink' | 'brand' | 'success' | 'warning' | 'destructive' | 'outline'
</script>

<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    variant?: BadgeVariant
  }

  let { variant = 'neutral', class: className, children, ...rest }: Props = $props()

  const variants: Record<BadgeVariant, string> = {
    neutral: 'bg-secondary text-secondary-foreground',
    ink: 'bg-ink text-paper',
    brand: 'bg-brand text-brand-foreground',
    success: 'bg-success-soft text-[var(--dt-green-700)]',
    warning: 'bg-warning-soft text-warning-strong',
    destructive: 'bg-destructive-soft text-[var(--dt-red-700)]',
    outline: 'border-2 border-ink text-foreground',
  }
</script>

<span
  data-slot="badge"
  class={cn(
    'inline-flex h-6 items-center gap-1 rounded-full px-2.5 text-xs font-semibold whitespace-nowrap [&_svg]:size-3',
    variants[variant],
    className,
  )}
  {...rest}
>
  {@render children?.()}
</span>
