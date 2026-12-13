import type { Live } from 'live_svelte'

export const reply = (live: Live | undefined, event: string, payload: Record<string, unknown> = {}) =>
  new Promise<void>((resolve) => (live ? live.pushEvent(event, payload, () => resolve()) : resolve()))
