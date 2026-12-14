export type SurfaceRole = 'card' | 'code' | 'table' | 'placeholder' | 'popup' | 'node' | 'node-group' | 'brand'

export const surfaceClasses: Record<SurfaceRole, string> = {
  card: 'rounded-xl border-2 border-sand-200 bg-card text-card-foreground',
  code: 'rounded-lg border-2 border-sand-200 bg-card',
  table: 'rounded-xl border-2 border-sand-200 bg-background',
  placeholder: 'rounded-xl border-2 border-dashed border-sand-300',
  popup: 'rounded-lg border-2 border-ink bg-popover text-popover-foreground shadow-lg',
  node: 'rounded-md border-2 border-border bg-popover text-popover-foreground',
  'node-group': 'rounded-lg border-2 border-border bg-secondary',
  brand: 'rounded-xl border-2 border-ink bg-ink text-paper',
}
