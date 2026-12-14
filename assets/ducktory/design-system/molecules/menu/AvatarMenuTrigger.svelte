<script lang="ts">
  import { MenuTrigger as Base } from '@ui-sdk/svelte/menu'
  import { buttonVariants } from '../../atoms/button/variants'

  let { label, name }: { label: string; name: string } = $props()
</script>

<Base aria-label={label} class={buttonVariants({ variant: 'outline', size: 'icon-sm', class: 'rounded-full' })}>
  {name.charAt(0).toUpperCase()}
</Base>
