<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText } from '../../tones'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLSpanElement> = $props()
</script>

<span class={cn('mt-tight block text-caption whitespace-nowrap', toneText.secondary, className)} {...rest} data-slot="detail-line" data-tone="secondary">
  {@render children?.()}
</span>
