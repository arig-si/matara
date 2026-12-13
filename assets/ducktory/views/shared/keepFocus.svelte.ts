import { tick } from 'svelte'

export function keepFocus(changes: () => unknown) {
  $effect.pre(() => {
    changes()
    const active = document.activeElement
    if (!(active instanceof HTMLElement) || active === document.body) return
    const id = active.id
    tick().then(() => {
      if (document.activeElement !== document.body) return
      const target = active.isConnected ? active : id ? document.getElementById(id) : null
      target?.focus({ preventScroll: true })
    })
  })
}
