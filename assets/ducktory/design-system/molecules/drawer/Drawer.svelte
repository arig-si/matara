<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Drawer as Base } from '@ui-sdk/svelte/drawer'

  let { open = $bindable(), side = 'right', ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:open {side} {...rest} />
