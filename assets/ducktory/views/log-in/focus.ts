export function focusWhenEnabled(form: HTMLFormElement) {
  const observer = new MutationObserver(focus)

  function focus() {
    const control = form.querySelector<HTMLElement>('[autofocus]:enabled')
    if (!control) return
    observer.disconnect()
    control.focus()
  }

  observer.observe(form, { subtree: true, attributes: true, attributeFilter: ['disabled'] })
  focus()

  return () => observer.disconnect()
}
