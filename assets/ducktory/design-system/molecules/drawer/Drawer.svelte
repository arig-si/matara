<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Drawer as Base } from '@ui-sdk/svelte/drawer'
  import { setDrawerBlocksPage } from './context'

  let { open = $bindable(), side = 'right', modal, ...rest }: ComponentProps<typeof Base> = $props()

  setDrawerBlocksPage(() => (modal ?? true) === true)
</script>

<Base bind:open {side} {modal} {...rest} />
