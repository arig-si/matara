<script lang="ts">
  import type { ComponentProps, Snippet } from 'svelte'
  import { FieldSet as Base } from '@ui-sdk/svelte/field'
  import { cn, type Without } from '../../utils'

  type Props = Without<ComponentProps<typeof Base>, 'children' | 'render'> & { children?: Snippet }

  let { class: className, children, ...rest }: Props = $props()
</script>

<Base class={cn('flex flex-col gap-4 border-0 p-0', className as string)} {...rest}>
  {#snippet render({ props })}
    <fieldset {...props}>{@render children?.()}</fieldset>
  {/snippet}
</Base>
