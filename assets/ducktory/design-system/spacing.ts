export type Gap = 'tight' | 'small' | 'medium' | 'large' | 'loose'

export const gapClasses: Record<Gap, string> = {
  tight: 'gap-tight',
  small: 'gap-small',
  medium: 'gap-medium',
  large: 'gap-large',
  loose: 'gap-loose',
}
