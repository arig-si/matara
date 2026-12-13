<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { TabsTab as Base } from '@ui-sdk/svelte/tabs'
  import { cn } from '../../utils'

  let { class: className, ...rest }: ComponentProps<typeof Base> = $props()
</script>

<Base class={cn('relative z-10 inline-flex h-8 cursor-pointer items-center justify-center gap-1.5 rounded-full px-4 text-sm font-semibold whitespace-nowrap text-muted-foreground transition-colors hover:text-foreground data-selected:text-paper focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring data-disabled:cursor-not-allowed data-disabled:opacity-50', className as string)} {...rest} />
