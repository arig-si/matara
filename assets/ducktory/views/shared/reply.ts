import type { Live } from 'live_svelte'

export const reply = <Response = unknown>(live: Live | undefined, event: string, payload: Record<string, unknown> = {}) =>
  new Promise<Response | undefined>((resolve) =>
    live ? live.pushEvent(event, payload, (response: Response) => resolve(response)) : resolve(undefined),
  )
