import components from "@ducktory/components"
import {getRender} from "live_svelte"

globalThis.render = getRender(components)
