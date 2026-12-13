<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { toneText, type Tone } from '../../tones'
  import { cn } from '../../utils'

  interface Props extends HTMLAttributes<HTMLTableRowElement> {
    tone?: Tone
  }

  let { tone, class: className, children, ...rest }: Props = $props()
</script>

<tr data-tone={tone} class={cn('border-t border-sand-200 first:border-t-0', tone && toneText[tone], className)} {...rest}>
  {@render children?.()}
</tr>
