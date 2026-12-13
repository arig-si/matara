<script lang="ts" module>
  export type DuckMood = 'default' | 'wink' | 'sleepy' | 'happy'
  export type DuckVariant = 'outline' | 'inverted'

  /**
   * Geometry, in a 222 × 180 box. Every curve is a circle and the beak's
   * left edge is the brand cut: 54° from horizontal (tan 36° = 0.7265).
   * outer: head (dome r89, corners r45) joined to the nub (r32) at crisp corners.
   * inner: the face, inset by the 22-unit head outline.
   * beak: fills the nub (r19) and cuts into the face.
   */
  export const DUCK_PATHS = {
    outer:
      'M0 89 A89 89 0 0 1 176.36 72 L190 72 A32 32 0 0 1 190 136 L178 136 A45 45 0 0 1 133 180 L45 180 A45 45 0 0 1 0 135 Z',
    inner: 'M22 89 A67 67 0 0 1 156 89 L156 135 A23 23 0 0 1 133 158 L45 158 A23 23 0 0 1 22 135 Z',
    beak: 'M156 85 L190 85 A19 19 0 0 1 190 123 L128.39 123 Z',
  }
</script>

<script lang="ts">
  import type { SVGAttributes } from 'svelte/elements'

  interface Props extends SVGAttributes<SVGSVGElement> {
    mood?: DuckMood
    /** outline: ink lines on a paper face. inverted: paper lines on an ink face, for dark grounds. */
    variant?: DuckVariant
    /** Accessible name. Leave empty when the duck sits next to visible text. */
    title?: string
  }

  let { mood = 'default', variant = 'outline', title = '', class: className, ...rest }: Props = $props()

  const eyes = {
    default: ['M83.5 67.5 V91.5', 'M123 67.5 V91.5'],
    wink: ['M68.5 88 Q83.5 62 98.5 88', 'M123 67.5 V91.5'],
    sleepy: ['M68.5 78 Q83.5 98 98.5 78', 'M108 78 Q123 98 138 78'],
    happy: ['M68.5 88 Q83.5 62 98.5 88', 'M108 88 Q123 62 138 88'],
  } satisfies Record<DuckMood, [string, string]>

  const line = $derived(variant === 'outline' ? 'var(--dt-ink)' : 'var(--dt-paper)')
  const face = $derived(variant === 'outline' ? 'var(--dt-paper)' : 'var(--dt-ink)')
</script>

<svg
  viewBox="0 0 222 180"
  xmlns="http://www.w3.org/2000/svg"
  role={title ? 'img' : undefined}
  aria-hidden={title ? undefined : 'true'}
  class={className}
  {...rest}
>
  {#if title}<title>{title}</title>{/if}
  <path d={DUCK_PATHS.outer} fill={line} />
  <path d={DUCK_PATHS.inner} fill={face} />
  {#each eyes[mood] as d (d)}
    <path {d} fill="none" stroke={line} stroke-width={d.includes('V') ? 18 : 15} stroke-linecap="round" />
  {/each}
  <path d={DUCK_PATHS.beak} fill="var(--dt-orange)" />
</svg>
