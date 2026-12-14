<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Separator as Base } from '@ui-sdk/svelte/separator'
  import { cn } from '../../utils'
  import SecondaryText from '../secondary-text/SecondaryText.svelte'

  type Props = ComponentProps<typeof Base> & {
    label?: string
  }

  let { label, class: className, ...rest }: Props = $props()

  const line =
    'shrink-0 bg-border data-[orientation=horizontal]:h-0.5 data-[orientation=horizontal]:w-full data-[orientation=vertical]:w-0.5 data-[orientation=vertical]:self-stretch rounded-full'
</script>

{#if label}
  <div class={cn('flex items-center gap-medium', className as string)} data-name="labeled-separator">
    <Base class={cn(line, 'flex-1')} decorative {...rest} />
    <SecondaryText>{label}</SecondaryText>
    <Base class={cn(line, 'flex-1')} decorative {...rest} />
  </div>
{:else}
  <Base class={cn(line, className as string)} {...rest} />
{/if}
