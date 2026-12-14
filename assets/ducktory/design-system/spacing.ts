export const gapClasses = {
  tight: 'gap-tight',
  small: 'gap-small',
  medium: 'gap-medium',
  large: 'gap-large',
  loose: 'gap-loose',
}

export type Gap = keyof typeof gapClasses

export const alignClasses = {
  start: 'items-start',
  center: 'items-center',
  end: 'items-end',
  baseline: 'items-baseline',
  stretch: 'items-stretch',
}

export type Align = keyof typeof alignClasses

export const justifyClasses = {
  start: 'justify-start',
  center: 'justify-center',
  end: 'justify-end',
  between: 'justify-between',
}

export type Justify = keyof typeof justifyClasses

export type StackElement = 'div' | 'section' | 'header' | 'nav' | 'ul' | 'li'
