export type Tone = 'secondary' | 'attention'

export const toneText: Record<Tone, string> = {
  secondary: 'text-muted-foreground',
  attention: 'text-brand-strong',
}
