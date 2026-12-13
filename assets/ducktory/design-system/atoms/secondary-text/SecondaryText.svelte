<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText } from '../../tones'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLSpanElement> = $props()
</script>

<span data-slot="secondary-text" data-tone="secondary" class={cn('text-caption', toneText.secondary, className)} {...rest}>
  {@render children?.()}
</span>
