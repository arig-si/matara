<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText } from '../../tones'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLSpanElement> = $props()
</script>

<span data-slot="attention-text" data-tone="attention" class={cn('text-caption font-semibold', toneText.attention, className)} {...rest}>
  {@render children?.()}
</span>
