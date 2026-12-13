<script lang="ts">
  import type { HTMLTableAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  interface Props extends HTMLTableAttributes {
    label: string
  }

  let { label, class: className, children, ...rest }: Props = $props()
</script>

<div role="region" aria-label={label} tabindex="0" class="max-w-full overflow-x-auto rounded-xl border-2 border-sand-200 bg-background">
  <table class={cn('w-full border-collapse text-left text-[0.9375rem]', className)} {...rest}>
    <caption class="sr-only">{label}</caption>
    {@render children?.()}
  </table>
</div>
