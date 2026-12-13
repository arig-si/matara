<script lang="ts" module>
  export interface Moment {
    datetime: string
    label: string
    exact: string
  }
</script>

<script lang="ts">
  import Tooltip from '../../atoms/tooltip/Tooltip.svelte'
  import { cn } from '../../utils'

  interface Props extends Moment {
    id?: string
    class?: string
  }

  let { datetime, label, exact, id, class: className }: Props = $props()
</script>

<Tooltip content={exact}>
  {#snippet children({ props })}
    <time {...props} {id} {datetime} tabindex="0" class={cn('cursor-help rounded-sm underline decoration-sand-400 decoration-dotted underline-offset-4', className)}>
      {label}<span class="sr-only">, {exact}</span>
    </time>
  {/snippet}
</Tooltip>
