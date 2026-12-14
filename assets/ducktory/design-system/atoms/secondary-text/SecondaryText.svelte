<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText } from '../../tones'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLSpanElement> {
    ownLine?: boolean
  }

  let { ownLine = false, class: className, children, ...rest }: Props = $props()
</script>

<span data-slot="secondary-text" data-tone="secondary" class={cn('text-caption', toneText.secondary, ownLine && 'mt-1 block whitespace-nowrap', className)} {...rest}>
  {@render children?.()}
</span>
