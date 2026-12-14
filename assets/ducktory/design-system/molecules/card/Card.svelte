<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { HTMLAttributes } from 'svelte/elements'
  import Surface from '../../atoms/surface/Surface.svelte'
  import type { Tone } from '../../tones'
  import { cn } from '../../utils'
  import CardHeader from './CardHeader.svelte'

  interface Props extends Omit<HTMLAttributes<HTMLElement>, 'title' | 'role'> {
    title?: string
    tone?: Extract<Tone, 'attention'>
    marks?: Snippet
    actions?: Snippet
  }

  let { title, tone, marks, actions, class: className, children, ...rest }: Props = $props()

  const titleId = $props.id()
</script>

<Surface
  surface="card"
  element={title ? 'section' : 'div'}
  aria-labelledby={title ? titleId : undefined}
  class={cn('flex flex-col gap-5 p-6 wrap-anywhere', tone === 'attention' && 'border-brand bg-popover', className as string)}
  {...rest}
  data-slot="card"
>
  {#if title}<CardHeader {title} {titleId} {tone} {marks} {actions} />{/if}
  {@render children?.()}
</Surface>
