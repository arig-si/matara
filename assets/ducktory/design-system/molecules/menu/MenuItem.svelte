<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { MenuItem as Base } from '@ui-sdk/svelte/menu'
  import { linkClasses } from '../../atoms/link/classes'
  import { cn } from '../../utils'

  type Props = ComponentProps<typeof Base> & {
    current?: boolean
    looksLikeLink?: boolean
  }

  let { current = false, looksLikeLink = false, class: className, ...rest }: Props = $props()
</script>

<Base class={cn('flex cursor-pointer items-center gap-2.5 rounded-md px-2.5 py-2 text-body outline-none select-none data-highlighted:bg-brand-soft data-disabled:cursor-not-allowed data-disabled:opacity-40 [&_svg]:size-4 [&_svg]:opacity-80', current && 'font-bold', looksLikeLink && linkClasses, className as string)} aria-current={current ? 'page' : undefined} {...rest} />
