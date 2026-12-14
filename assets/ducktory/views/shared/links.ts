import type { HTMLAnchorAttributes } from 'svelte/elements'

export type LinkAttributes = HTMLAnchorAttributes & Record<`data-${string}`, string>

export const navigate = (href: string): LinkAttributes => ({
  href,
  'data-phx-link': 'redirect',
  'data-phx-link-state': 'push',
})

export const patch = (href: string, history: 'push' | 'replace' = 'push'): LinkAttributes => ({
  href,
  'data-phx-link': 'patch',
  'data-phx-link-state': history,
})
