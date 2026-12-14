<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { CollapsibleTrigger as Base } from '@ui-sdk/svelte/collapsible'
  import { buttonVariants } from '../../atoms/button/variants'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={buttonVariants({ variant: 'link', class: className as string })} {...rest} />
