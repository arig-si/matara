<script lang="ts">
  import Tooltip from '../../atoms/tooltip/Tooltip.svelte'
  import { cn } from '../../utils'

  interface Props {
    datetime: string
    label: string
    exact: string
    class?: string
  }

  let { datetime, label, exact, class: className }: Props = $props()
</script>

<Tooltip content={exact}>
  {#snippet children({ props })}
    <button {...props} type="button" class={cn('cursor-help rounded-sm underline decoration-sand-400 decoration-dotted underline-offset-4', className)}>
      <time {datetime}>{label}</time>
      <span class="sr-only">, {exact}</span>
    </button>
  {/snippet}
</Tooltip>
