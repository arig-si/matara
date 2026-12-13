import components from "@ducktory/components"
import {getRender} from "live_svelte"

const render = getRender(components)

globalThis.render = (name, props, slots) => {
  const result = render(name, props, slots)
  const styles = []
  const head = result.head.replace(/<style[^>]*>([\s\S]*?)<\/style>/g, (_tag, css) => {
    styles.push(css)
    return ""
  })
  return {...result, head, css: {code: styles.join("\n"), map: ""}}
}
