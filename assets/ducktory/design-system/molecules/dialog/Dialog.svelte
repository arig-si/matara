<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Dialog as Base } from '@ui-sdk/svelte/dialog'

  let { open = $bindable(), ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base bind:open {...rest} />
