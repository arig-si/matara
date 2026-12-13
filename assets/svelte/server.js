import components from "@app/components"
import {getRender} from "live_svelte"

globalThis.render = getRender(components)
