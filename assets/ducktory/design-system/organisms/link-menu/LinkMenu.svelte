<script lang="ts" module>
  import type { HTMLAnchorAttributes } from 'svelte/elements'

  export interface LinkMenuItem {
    id: string
    link: HTMLAnchorAttributes & Record<`data-${string}`, string>
    current?: boolean
  }
</script>

<script lang="ts" generics="Item extends LinkMenuItem">
  import type { Snippet } from 'svelte'
  import { ChevronDownIcon } from '@lucide/svelte'
  import { Menu, MenuContent, MenuItem, MenuTrigger } from '../../molecules/menu'
  import { buttonVariants } from '../../atoms/button'

  interface Props {
    label: string
    items: Item[]
    item: Snippet<[Item]>
    more?: { label: string; onSelect: () => void }
  }

  let { label, items, item, more }: Props = $props()
</script>

<Menu>
  <MenuTrigger class={buttonVariants({ variant: 'outline', size: 'sm' })}>{label} <ChevronDownIcon aria-hidden="true" /></MenuTrigger>
  <MenuContent class="max-h-80 min-w-32 overflow-y-auto">
    {#each items as entry (entry.id)}
      <MenuItem value={entry.id} class="whitespace-nowrap aria-[current=page]:font-bold">
        {#snippet render({ props })}
          <a {...props} {...entry.link} aria-current={entry.current ? 'page' : undefined}>{@render item(entry)}</a>
        {/snippet}
      </MenuItem>
    {/each}
    {#if more}
      <MenuItem value="more" closeOnSelect={false} class="font-semibold underline decoration-brand decoration-2 underline-offset-4" onSelect={more.onSelect}>
        {more.label}
      </MenuItem>
    {/if}
  </MenuContent>
</Menu>
