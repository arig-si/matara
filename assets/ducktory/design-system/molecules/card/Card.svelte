<script lang="ts">
  import type { Snippet } from 'svelte'
  import type { HTMLAttributes } from 'svelte/elements'
  import Surface from '../../atoms/surface/Surface.svelte'
  import { cn } from '../../utils'
  import CardHeader from './CardHeader.svelte'

  interface Props extends Omit<HTMLAttributes<HTMLElement>, 'title' | 'role'> {
    title?: string
    marks?: Snippet
    actions?: Snippet
  }

  let { title, marks, actions, class: className, children, ...rest }: Props = $props()

  const titleId = $props.id()
</script>

<Surface
  data-slot="card"
  surface="card"
  element={title ? 'section' : 'div'}
  aria-labelledby={title ? titleId : undefined}
  class={cn('flex flex-col gap-5 p-6 wrap-anywhere', className as string)}
  {...rest}
>
  {#if title}<CardHeader {title} {titleId} {marks} {actions} />{/if}
  {@render children?.()}
</Surface>
