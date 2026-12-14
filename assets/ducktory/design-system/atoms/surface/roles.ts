export type SurfaceRole = 'raised' | 'inset' | 'frame' | 'placeholder' | 'overlay'

export const surfaceClasses: Record<SurfaceRole, string> = {
  raised: 'rounded-xl border-2 border-sand-200 bg-card text-card-foreground',
  inset: 'rounded-lg border-2 border-sand-200 bg-card',
  frame: 'rounded-xl border-2 border-sand-200 bg-background',
  placeholder: 'rounded-xl border-2 border-dashed border-sand-300',
  overlay: 'rounded-lg border-2 border-ink bg-popover text-popover-foreground shadow-lg',
}
