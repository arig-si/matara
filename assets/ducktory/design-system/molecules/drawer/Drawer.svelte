<script lang="ts">
  import type { ComponentProps } from 'svelte'
  import { Drawer as Base } from '@ui-sdk/svelte/drawer'
  import { setDrawerBlocksPage } from './context'

  type Props = ComponentProps<typeof Base>
  type OpenChange = NonNullable<Props['onOpenChange']>

  let { open = $bindable(), side = 'right', modal, closeOnOutsidePress, dismissible, onOpenChange, ...rest }: Props = $props()

  const closesBesidePage = $derived(modal === false && closeOnOutsidePress === true)

  setDrawerBlocksPage(() => (modal ?? true) === true)

  const openChanged: OpenChange = (next, details) => {
    const pressedLink = details.reason === 'outside-press' && (details.event?.target as Element | null)?.closest('a')
    if (closesBesidePage && !next && pressedLink) {
      details.cancel()
      return
    }
    onOpenChange?.(next, details)
  }

  function escapeFromPage(event: KeyboardEvent) {
    if (!closesBesidePage || !open || dismissible === false) return
    if (event.key !== 'Escape' || event.defaultPrevented) return
    let canceled = false
    onOpenChange?.(false, { reason: 'escape-key', event, cancel: () => (canceled = true) } as Parameters<OpenChange>[1])
    if (!canceled) open = false
  }
</script>

<svelte:window onkeydown={escapeFromPage} />

<Base bind:open {side} {modal} {closeOnOutsidePress} {dismissible} onOpenChange={openChanged} {...rest} />
