import { render } from 'svelte/server'
import Harness from './Collapsible.svelte'

globalThis.run = () => render(Harness).body
