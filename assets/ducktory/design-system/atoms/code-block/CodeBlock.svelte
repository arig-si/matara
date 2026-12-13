<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'

  let { class: className, children, ...rest }: HTMLAttributes<HTMLPreElement> = $props()
</script>

<pre data-slot="code-block" class={cn('rounded-lg border-2 border-sand-200 bg-card p-4 text-left font-mono text-sm whitespace-pre-wrap text-foreground wrap-break-word', className)} {...rest}>{@render children?.()}</pre>
