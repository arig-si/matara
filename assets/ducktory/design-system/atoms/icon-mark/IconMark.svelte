<script lang="ts">
  import type { Component } from 'svelte'
  import { cn } from '../../utils'

  interface Props {
    icon: Component<{ class?: string; 'aria-hidden'?: 'true' }>
    label: string
    filled?: boolean
  }

  let { icon: Icon, label, filled = false }: Props = $props()
</script>

<span data-slot="icon-mark" class="inline-flex shrink-0" title={label}>
  <Icon class={cn('size-4', filled && 'fill-current')} aria-hidden="true" />
  <span class="sr-only">{label}</span>
</span>
