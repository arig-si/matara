<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface Crumb {
    label: string
    link?: HTMLAnchorAttributes
  }
</script>

<script lang="ts">
  import { ChevronRightIcon } from '@lucide/svelte'

  let { items }: { items: Crumb[] } = $props()
</script>

<nav aria-label="Breadcrumb" class="min-w-0 text-sm">
  <ol class="flex flex-wrap items-center gap-1.5 text-muted-foreground">
    {#each items as crumb, i (i)}
      <li class="flex min-w-0 items-center gap-1.5">
        {#if i > 0}<ChevronRightIcon class="size-3.5 shrink-0" aria-hidden="true" />{/if}
        {#if crumb.link}
          <a {...crumb.link} class="rounded-sm font-semibold underline decoration-brand decoration-2 underline-offset-4 wrap-anywhere hover:text-foreground">{crumb.label}</a>
        {:else}
          <span aria-current="page" class="wrap-anywhere">{crumb.label}</span>
        {/if}
      </li>
    {/each}
  </ol>
</nav>
