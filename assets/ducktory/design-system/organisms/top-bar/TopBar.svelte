<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface TopBarLink {
    label: string
    link: HTMLAnchorAttributes
    current?: boolean
    count?: number
    countLabel?: string
  }
</script>

<script lang="ts">
  import type { Snippet } from 'svelte'
  import Logo from '../../molecules/logo/Logo.svelte'
  import { cn } from '../../utils'

  interface Props {
    home: HTMLAnchorAttributes
    links?: TopBarLink[]
    end?: Snippet
  }

  let { home, links = [], end }: Props = $props()
</script>

<header class="border-b-2 border-sand-200 bg-card">
  <nav aria-label="Main navigation" class="mx-auto flex max-w-6xl flex-wrap items-center gap-x-6 gap-y-2 px-4 py-3 sm:px-8">
    <a {...home} class="rounded-md text-base focus-visible:outline-2 focus-visible:outline-offset-4 focus-visible:outline-ring"><Logo class="text-[1.25rem]" /></a>
    <ul class="order-last flex w-full gap-1 sm:order-none sm:w-auto">
      {#each links as entry (entry.label)}
        <li>
          <a
            {...entry.link}
            aria-current={entry.current ? 'page' : undefined}
            class={cn('flex items-center gap-2 rounded-md px-3 py-1.5 text-body font-semibold hover:bg-accent focus-visible:outline-2 focus-visible:outline-ring', entry.current && 'bg-accent')}
          >
            {entry.label}
            {#if entry.count}
              <span class="inline-flex h-5 min-w-5 items-center justify-center rounded-full bg-brand px-1.5 text-xs font-bold text-brand-foreground">
                <span aria-hidden="true">{entry.count}</span>
                <span class="sr-only">{entry.countLabel ?? entry.count}</span>
              </span>
            {/if}
          </a>
        </li>
      {/each}
    </ul>
    <div class="ml-auto flex items-center gap-2">{@render end?.()}</div>
  </nav>
</header>
