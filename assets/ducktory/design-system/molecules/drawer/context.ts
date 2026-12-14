import { createContext } from 'svelte'

export const [getDrawerBlocksPage, setDrawerBlocksPage] = createContext<() => boolean>()
