export type Tone = 'secondary' | 'attention'

export const toneText: Record<Tone, string> = {
  secondary: 'text-muted-foreground',
  attention: 'text-brand-strong',
}

export const toneSurface: Record<Tone, string> = {
  secondary: '',
  attention: 'border-brand bg-popover',
}
