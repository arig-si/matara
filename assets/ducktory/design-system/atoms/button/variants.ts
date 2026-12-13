import { cn } from '../../utils'

export type ButtonVariant = 'primary' | 'brand' | 'secondary' | 'outline' | 'ghost' | 'destructive' | 'destructive-secondary' | 'link'
export type ButtonSize = 'sm' | 'md' | 'lg' | 'icon' | 'icon-sm'

const base =
  'inline-flex shrink-0 cursor-pointer items-center justify-center gap-2 whitespace-nowrap rounded-md font-semibold select-none ' +
  'transition-[background-color,color,box-shadow,translate] duration-150 active:translate-y-px ' +
  'focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring ' +
  'disabled:pointer-events-none disabled:opacity-50 aria-disabled:pointer-events-none aria-disabled:opacity-50 ' +
  "[&_svg]:pointer-events-none [&_svg]:shrink-0 [&_svg:not([class*='size-'])]:size-4"

const variants: Record<ButtonVariant, string> = {
  primary: 'bg-primary text-primary-foreground hover:bg-sand-800 shadow-sm',
  brand: 'bg-brand text-brand-foreground hover:bg-duck-400 shadow-sm',
  secondary: 'bg-secondary text-secondary-foreground hover:bg-sand-300',
  outline: 'border-2 border-ink bg-transparent text-foreground hover:bg-accent',
  ghost: 'bg-transparent text-foreground hover:bg-accent',
  destructive: 'bg-destructive text-destructive-foreground hover:brightness-90 shadow-sm',
  'destructive-secondary': 'bg-transparent text-destructive hover:bg-accent',
  link: 'h-auto px-0 text-foreground underline decoration-brand decoration-2 underline-offset-4 hover:decoration-ink',
}

const sizes: Record<ButtonSize, string> = {
  sm: 'h-8 px-3 text-sm',
  md: 'h-10 px-4 text-body',
  lg: 'h-12 px-6 text-base rounded-lg',
  icon: 'size-10',
  'icon-sm': 'size-8',
}

/** Button styles as a class string, for anything that should look like a button (a trigger, a link). */
export function buttonVariants({
  variant = 'primary',
  size = 'md',
  class: className,
}: { variant?: ButtonVariant; size?: ButtonSize; class?: string | null } = {}) {
  return cn(base, variants[variant], variant === 'link' ? '' : sizes[size], className)
}
