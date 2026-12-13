import { tick } from 'svelte'

export function keepFocus(changes: () => unknown) {
  $effect.pre(() => {
    changes()
    const active = document.activeElement
    if (!(active instanceof HTMLElement) || active === document.body) return
    tick().then(() => {
      if (active.isConnected && document.activeElement === document.body) active.focus({ preventScroll: true })
    })
  })
}
